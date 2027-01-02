import 'package:airway/core/widgets/customer_ui.dart';
import 'package:airway/core/localization/airway_text.dart';
import 'package:airway/core/network/platform_io.dart';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:airway/features/catalog/data/catalog_api.dart';
import 'package:airway/features/catalog/data/catalog_models.dart';
import 'package:airway/features/booking/data/booking_api.dart';

class CartItemPreferencesScreen extends StatefulWidget {
  final int cartItemId;
  final int serviceId;
  final String serviceTitle;
  final Map<String, dynamic> categoryAnswers;
  final Map<String, dynamic> initialAnswers;
  final String initialNotes;
  final bool hasIssuePhoto;

  const CartItemPreferencesScreen({
    super.key,
    required this.cartItemId,
    required this.serviceId,
    required this.serviceTitle,
    required this.categoryAnswers,
    required this.initialAnswers,
    this.initialNotes = '',
    this.hasIssuePhoto = false,
  });

  @override
  State<CartItemPreferencesScreen> createState() => _CartItemPreferencesScreenState();
}

class _CartItemPreferencesScreenState extends State<CartItemPreferencesScreen> {
  static const green = CustomerUi.accent;
  static const ink = CustomerUi.ink;
  static const muted = CustomerUi.sub;
  static const line = CustomerUi.line;

  Service? service;
  bool loading = true;
  bool saving = false;
  String? error;
  final Map<String, dynamic> answers = {};
  final Map<String, dynamic> categoryAnswers = {};
  final Map<String, TextEditingController> controllers = {};
  final TextEditingController notesController = TextEditingController();
  final ImagePicker picker = ImagePicker();
  File? selectedPhoto;
  bool removeExistingPhoto = false;
  final Map<String, File> selectedFormPhotos = {};
  final Set<String> removedFormPhotos = {};

  @override
  void initState() {
    super.initState();
    answers.addAll(widget.initialAnswers);
    notesController.text = widget.initialNotes;
    categoryAnswers.addAll(widget.categoryAnswers);
    _load();
  }

  @override
  void dispose() {
    for (final controller in controllers.values) {
      controller.dispose();
    }
    notesController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    if (!loading) setState(() { loading = true; error = null; });
    try {
      final value = await CatalogApi.getService(
        widget.serviceId,
        categoryAnswers: categoryAnswers,
      );
      if (!mounted) return;
      setState(() {
        service = value;
        loading = false;
      });
    } catch (e) {
      if (mounted) setState(() { error = e.toString(); loading = false; });
    }
  }

  List<CatalogFormField> get visibleFields {
    final combined = <String, dynamic>{...categoryAnswers, ...answers};
    return (service?.formFields ?? const <CatalogFormField>[])
        .where((field) => !categoryAnswers.containsKey(field.key))
        .where((field) => field.isVisibleFor(combined))
        .toList();
  }

  void _setAnswer(String key, dynamic value) {
    setState(() {
      answers[key] = value;
      var changed = true;
      while (changed) {
        changed = false;
        final visible = visibleFields.map((field) => field.key).toSet();
        final stale = answers.keys.where((key) => !visible.contains(key)).toList();
        if (stale.isNotEmpty) {
          for (final key in stale) {
            answers.remove(key);
            selectedFormPhotos.remove(key);
            controllers.remove(key)?.dispose();
          }
          changed = true;
        }
      }
    });
  }

  Future<void> _pickFormPhoto(String fieldKey, ImageSource source) async {
    try {
      final picked = await picker.pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (picked != null && mounted) {
        setState(() {
          selectedFormPhotos[fieldKey] = pickedFile(picked);
          removedFormPhotos.remove(fieldKey);
          answers[fieldKey] = 'uploaded';
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not select photo: $e')),
        );
      }
    }
  }

  Future<void> _pickIssuePhoto(ImageSource source) async {
    try {
      final picked = await picker.pickImage(
        source: source,
        imageQuality: 82,
        maxWidth: 1600,
        maxHeight: 1600,
      );
      if (picked != null && mounted) {
        setState(() {
          selectedPhoto = pickedFile(picked);
          removeExistingPhoto = false;
        });
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not select photo: $e')),
        );
      }
    }
  }

  Future<void> _save() async {
    if (saving) return;
    FocusScope.of(context).unfocus();
    for (final field in visibleFields) {
      final value = answers[field.key];
      final hasSelectedPhoto = selectedFormPhotos.containsKey(field.key);
      if (field.fieldType == 'photo' && field.isRequired &&
          !hasSelectedPhoto && value?.toString() != 'uploaded') {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Please upload: ${field.label}')),
        );
        return;
      }
      if (field.fieldType != 'photo' && field.isRequired &&
          (value == null || value.toString().trim().isEmpty)) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Please complete: ${field.label}')),
        );
        return;
      }
    }
    final visibleKeys = visibleFields.map((field) => field.key).toSet();
    final visibleAnswers = Map<String, dynamic>.fromEntries(
      answers.entries.where((entry) => visibleKeys.contains(entry.key)),
    );
    setState(() => saving = true);
    try {
      // Upload replacements first so required photo fields already have valid
      // server-side metadata when the cart answers are validated.
      for (final entry in selectedFormPhotos.entries) {
        await BookingApi.uploadCartItemFormPhoto(
          itemId: widget.cartItemId,
          fieldKey: entry.key,
          photo: entry.value,
        );
      }
      for (final fieldKey in removedFormPhotos) {
        if (!selectedFormPhotos.containsKey(fieldKey)) {
          await BookingApi.removeCartItemFormPhoto(widget.cartItemId, fieldKey);
        }
      }
      await BookingApi.updateCartItem(
        itemId: widget.cartItemId,
        data: {
          'form_answers': visibleAnswers,
          'category_answers': categoryAnswers,
          'notes': notesController.text.trim(),
        },
      );
      if (selectedPhoto != null) {
        await BookingApi.uploadCartItemIssuePhoto(
          itemId: widget.cartItemId,
          photo: selectedPhoto!,
        );
      } else if (removeExistingPhoto) {
        await BookingApi.removeCartItemIssuePhoto(widget.cartItemId);
      }
      if (!mounted) return;
      Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() => saving = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save preferences: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AirwayText.tr;
    return PopScope(
      canPop: !saving,
      child: Scaffold(
        backgroundColor: Colors.white,
        appBar: CustomerUi.bar(t('Service preferences', 'सेवा की पसंद')),
        body: SafeArea(top: false, child: CustomerUi.frame(
          loading ? const Center(child: CircularProgressIndicator(color: green))
              : error != null ? ListView(children: [
                  CustomerMessage(
                    icon: Icons.cloud_off_outlined,
                    title: t('Could not load preferences', 'सेवा की पसंद लोड नहीं हुई'),
                    detail: t('Check your connection and try again.', 'कनेक्शन जाँचें और फिर कोशिश करें।'),
                    action: t('Retry', 'फिर कोशिश करें'), onPressed: _load,
                  ),
                ])
              : Column(children: [
                  Expanded(child: AbsorbPointer(absorbing: saving, child: ListView(
                    keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                    children: [
                      CustomerPanel(color: CustomerUi.soft, child: Row(children: [
                        const CustomerIcon(Icons.tune_rounded),
                        const SizedBox(width: 10),
                        Expanded(child: Text(widget.serviceTitle, style: CustomerUi.heading)),
                      ])),
                      const SizedBox(height: 18),
                      if (service?.categoryRootSlug.toLowerCase() == 'electrical') ...[
                      Text(AirwayText.tr('Issue photo (optional)', 'समस्या की फ़ोटो (वैकल्पिक)'), style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w800, color: ink,
                      )),
                      const SizedBox(height: 8),
                      if (selectedPhoto != null)
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: Image(image: pickedImage(selectedPhoto!), height: 170, fit: BoxFit.cover),
                        )
                      else if (widget.hasIssuePhoto && !removeExistingPhoto)
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: BoxDecoration(
                            color: const Color(0xFFF4F6F3),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Row(children: [
                            Icon(Icons.check_circle, color: green),
                            SizedBox(width: 8),
                            Expanded(child: Text(AirwayText.tr('A photo is attached to this service', 'सेवा के साथ फ़ोटो जुड़ी है'))),
                          ]),
                        ),
                      Wrap(
                        spacing: 8,
                        children: [
                          OutlinedButton.icon(
                            onPressed: saving ? null : () => _pickIssuePhoto(ImageSource.camera),
                            icon: const Icon(Icons.camera_alt_outlined),
                            label: Text(AirwayText.tr('Camera', 'कैमरा')),
                          ),
                          OutlinedButton.icon(
                            onPressed: saving ? null : () => _pickIssuePhoto(ImageSource.gallery),
                            icon: const Icon(Icons.photo_library_outlined),
                            label: Text(AirwayText.tr('Gallery', 'गैलरी')),
                          ),
                          if ((widget.hasIssuePhoto && !removeExistingPhoto) || selectedPhoto != null)
                            TextButton.icon(
                              onPressed: saving ? null : () => setState(() {
                                selectedPhoto = null;
                                removeExistingPhoto = true;
                              }),
                              icon: const Icon(Icons.delete_outline),
                              label: Text(AirwayText.tr('Remove', 'हटाएँ')),
                            ),
                        ],
                      ),
                      const SizedBox(height: 16),
                      Text(AirwayText.tr('Issue description (optional)', 'समस्या का विवरण (वैकल्पिक)'), style: TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w800, color: ink,
                      )),
                      const SizedBox(height: 8),
                      TextField(
                        controller: notesController,
                        minLines: 2,
                        maxLines: 4,
                        maxLength: 1000,
                        decoration: InputDecoration(
                          hintText: AirwayText.tr('Describe the problem or add instructions', 'समस्या बताएँ या निर्देश दें'),
                          border: OutlineInputBorder(),
                        ),
                      ),
                      ],
                      const SizedBox(height: 22),
                      if (service?.supportsProfessionalPreference == true) ...[
                        Text(AirwayText.tr('Professional preference', 'प्रोफ़ेशनल की पसंद'), style: TextStyle(
                          fontSize: 14, fontWeight: FontWeight.w800, color: ink,
                        )),
                        const SizedBox(height: 8),
                        if (service?.requiresFemaleWorker == true)
                          Text(AirwayText.tr('This service requires a female professional.', 'इस सेवा के लिए महिला प्रोफ़ेशनल आवश्यक हैं।'),
                            style: TextStyle(color: muted, fontSize: 13))
                        else ...[
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.zero,
                            title: Text(AirwayText.tr('No preference', 'कोई विशेष पसंद नहीं')),
                            value: 'any',
                            groupValue: categoryAnswers['professional_preference']?.toString() ?? 'any',
                            onChanged: (value) => setState(() => categoryAnswers['professional_preference'] = value),
                          ),
                          RadioListTile<String>(
                            contentPadding: EdgeInsets.zero,
                            title: Text(AirwayText.tr('Female professional', 'महिला प्रोफ़ेशनल')),
                            value: 'female',
                            groupValue: categoryAnswers['professional_preference']?.toString() ?? 'any',
                            onChanged: (value) => setState(() => categoryAnswers['professional_preference'] = value),
                          ),
                        ],
                        const SizedBox(height: 12),
                      ],
                      for (final field in visibleFields) ...[
                        _field(field),
                        const SizedBox(height: 14),
                      ],
                      if (visibleFields.isEmpty)
                        Text(AirwayText.tr('No additional preferences are required for this service.', 'इस सेवा के लिए अतिरिक्त पसंद की ज़रूरत नहीं है।'),
                          style: TextStyle(color: muted)),
                    ],
                  ))),
                  SafeArea(top: false, child: Padding(
                    padding: const EdgeInsets.all(18),
                    child: SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: saving ? null : _save,
                        style: CustomerUi.primary,
                        child: saving
                            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                            : Text(t('Save preferences', 'पसंद सेव करें')),
                      ),
                    ),
                  )),
                ]),
        )),
      ),
    );
  }

  Widget _field(CatalogFormField field) {
    final decoration = InputDecoration(
      labelText: field.isRequired ? '${field.label} *' : field.label,
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(13), borderSide: const BorderSide(color: line)),
      enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(13), borderSide: const BorderSide(color: line)),
    );
    if (field.fieldType == 'select' || field.fieldType == 'choice') {
      final options = field.options.map((raw) {
        if (raw is Map) {
          return MapEntry(
            raw['value']?.toString() ?? raw['label']?.toString() ?? '',
            raw['label']?.toString() ?? raw['value']?.toString() ?? '',
          );
        }
        return MapEntry(raw.toString(), raw.toString());
      }).where((entry) => entry.key.isNotEmpty).toList();
      return DropdownButtonFormField<String>(
        value: answers[field.key]?.toString(),
        decoration: decoration,
        items: options.map((option) => DropdownMenuItem(
          value: option.key, child: Text(option.value),
        )).toList(),
        onChanged: (value) => _setAnswer(field.key, value),
      );
    }
    if (field.fieldType == 'photo') {
      final selected = selectedFormPhotos[field.key];
      final attached = answers[field.key]?.toString() == 'uploaded' &&
          !removedFormPhotos.contains(field.key);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(field.isRequired ? '${field.label} *' : field.label,
              style: const TextStyle(fontWeight: FontWeight.w700)),
          const SizedBox(height: 8),
          if (selected != null)
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: Image(image: pickedImage(selected), height: 140, width: double.infinity, fit: BoxFit.cover),
            )
          else if (attached)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF3F6F3),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(children: [
                Icon(Icons.check_circle_outline, color: green),
                SizedBox(width: 8),
                Expanded(child: Text('Photo attached securely')),
              ]),
            ),
          if (selected != null || attached)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: saving ? null : () {
                  setState(() {
                    selectedFormPhotos.remove(field.key);
                    removedFormPhotos.add(field.key);
                    answers.remove(field.key);
                  });
                },
                icon: const Icon(Icons.delete_outline),
                label: Text(AirwayText.tr('Remove photo', 'फ़ोटो हटाएँ')),
              ),
            )
          else
            Row(children: [
              Expanded(child: OutlinedButton.icon(
                onPressed: saving ? null : () => _pickFormPhoto(field.key, ImageSource.camera),
                icon: const Icon(Icons.camera_alt_outlined),
                label: Text(AirwayText.tr('Camera', 'कैमरा')),
              )),
              const SizedBox(width: 8),
              Expanded(child: OutlinedButton.icon(
                onPressed: saving ? null : () => _pickFormPhoto(field.key, ImageSource.gallery),
                icon: const Icon(Icons.photo_library_outlined),
                label: Text(AirwayText.tr('Gallery', 'गैलरी')),
              )),
            ]),
        ],
      );
    }
    if (field.fieldType == 'date') {
      final selected = DateTime.tryParse(answers[field.key]?.toString() ?? '');
      return InkWell(
        onTap: () async {
          final picked = await showDatePicker(
            context: context,
            initialDate: selected ?? DateTime.now(),
            firstDate: DateTime(1900),
            lastDate: DateTime(2100),
          );
          if (picked != null) {
            _setAnswer(field.key, '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}');
          }
        },
        child: InputDecorator(
          decoration: decoration,
          child: Text(selected == null ? 'Select date' : '${selected.day}/${selected.month}/${selected.year}'),
        ),
      );
    }
    final controller = controllers.putIfAbsent(
      field.key,
      () => TextEditingController(text: answers[field.key]?.toString() ?? ''),
    );
    return TextField(
      controller: controller,
      decoration: decoration,
      keyboardType: field.fieldType == 'number' ? TextInputType.number : TextInputType.text,
      maxLines: field.fieldType == 'textarea' ? 3 : 1,
      onChanged: (value) => _setAnswer(field.key, value),
    );
  }
}
