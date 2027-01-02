// Standalone model file - no part directive

bool _workerBool(dynamic value, {bool fallback = false}) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) {
    switch (value.trim().toLowerCase()) {
      case 'true': case '1': case 'yes': return true;
      case 'false': case '0': case 'no': return false;
    }
  }
  return fallback;
}

double? _parseWorkerRating(dynamic value) {
  if (value == null) return null;
  final parsed = value is num ? value.toDouble() : double.tryParse(value.toString().trim());
  return parsed != null && parsed.isFinite ? parsed : null;
}

String workerCustomerAnswerLabel(String key, dynamic value) {
  if (key == 'professional_preference') {
    return value?.toString() == 'female'
        ? 'Professional requirement: Female professional'
        : 'Professional requirement: No preference';
  }
  const labels = {
    'vehicle_kind': 'Vehicle',
    'vehicle_make': 'Company',
    'vehicle_model': 'Model',
    'vehicle_type_label': 'Vehicle size',
  };
  return '${labels[key] ?? key.replaceAll('_', ' ')}: $value';
}

class WorkerBank {
  const WorkerBank({
    required this.holder,
    required this.name,
    required this.ifsc,
    required this.last4,
    required this.demo,
    this.verification,
    this.version,
  });

  final String holder, name, ifsc, last4;
  final bool demo;
  // Previews have a short-lived verification token. Saved banks have a version.
  final String? verification, version;
  String get masked => '$name · •••• $last4';

  factory WorkerBank.fromMap(Map map) => WorkerBank(
    holder: map['holder_name'] as String,
    name: map['bank_name'] as String,
    ifsc: map['ifsc'] as String,
    last4: map['last4'] as String,
    demo: map['demo'] == true,
    verification: map['verification'] as String?,
    version: map['version'] as String?,
  );
}

class WorkerProfile {
  final int? id;
  final String status;
  final String? name;
  final String? phone;
  final WorkerBank? bank;
  final bool hasBasePin;
  final bool isOnline;
  final double? ratingAvg;
  final int ratingCount;
  final List<int> ratingBreakdown;
  final Map<String, dynamic> performance;
  bool get hasRatings => ratingCount > 0 && (ratingAvg ?? 0) > 0;
  final int? experienceYears;
  final String? rejectionReason;
  final String? qualification;
  final String? equipmentDetails;
  final String? residentialAddress;
  final String? landmark;
  final String? bio;
  final String? photoUrl;
  final List<Map<String, dynamic>> serviceItems;
  final List<String> services;
  final List<String> zones;
  final List<Map<String, dynamic>> schedules;
  final List<Map<String, dynamic>> documents;

  WorkerProfile({
    this.id,
    required this.status,
    this.name,
    this.phone,
    this.bank,
    this.hasBasePin = false,
    required this.isOnline,
    this.ratingAvg,
    this.ratingCount = 0,
    this.ratingBreakdown = const [],
    this.performance = const {},
    this.experienceYears,
    this.rejectionReason,
    this.qualification,
    this.equipmentDetails,
    this.residentialAddress,
    this.landmark,
    this.bio,
    this.photoUrl,
    this.serviceItems = const [],
    this.services = const [],
    this.zones = const [],
    this.schedules = const [],
    this.documents = const [],
  });

  factory WorkerProfile.fromMap(Map<String, dynamic> map) {
    return WorkerProfile(
      id: map['id'] as int?,
      status: map['status'] as String? ?? 'pending',
      name: map['name'] as String?,
      phone: map['phone'] as String?,
      bank: map['payout_bank'] is Map ? WorkerBank.fromMap(map['payout_bank'] as Map) : null,
      hasBasePin: map['latitude'] != null && map['longitude'] != null,
      isOnline: _workerBool(map['is_online']),
      ratingAvg: _parseWorkerRating(map['rating_avg']),
      ratingCount: int.tryParse('${map['rating_count']}') ?? 0,
      ratingBreakdown: map['rating_breakdown'] is List
          ? [for (final n in map['rating_breakdown']) int.tryParse('$n') ?? 0] : const [],
      performance: Map<String, dynamic>.from(map['performance'] as Map? ?? const {}),
      experienceYears: map['experience_years'] as int?,
      rejectionReason: map['rejection_reason'] as String?,
      qualification: map['qualification'] as String?,
      equipmentDetails: map['equipment_details'] as String?,
      residentialAddress: map['residential_address'] as String?,
      landmark: map['landmark'] as String?,
      bio: map['bio'] as String?,
      photoUrl: map['photo_url']?.toString(),
      serviceItems: (map['services'] as List? ?? [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      services: (map['services'] as List? ?? [])
          .whereType<Map>()
          .map((item) => item['service_title']?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toList(),
      zones: (map['zones'] as List? ?? [])
          .whereType<Map>()
          .map((item) => item['zone_name']?.toString() ?? '')
          .where((value) => value.isNotEmpty)
          .toList(),
      schedules: (map['schedules'] as List? ?? [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      documents: (map['documents'] as List? ?? [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
    );
  }
}

class WorkerOffer {
  static const pending = 'pending';
  static const accepted = 'accepted';
  static const declined = 'declined';
  static const expired = 'expired';
  static const withdrawn = 'withdrawn';

  final int id;
  final int bookingId;
  final bool cancelled;
  final String status;
  final String statusDisplay;
  final DateTime offeredAt;
  final int alertCount;
  final DateTime? lastAlertAt;

  String get alertKey => '$id:${offeredAt.microsecondsSinceEpoch}:$alertCount';
  final DateTime? expiresAt;
  final String? workerName;
  final String? workerPhone;
  final String? serviceTitle;
  final String? customerName;
  final Map<String, dynamic> customerReputation;
  final String? serviceDescription;
  final List<String> serviceMaterialRequirements;
  final String? serviceImageUrl;
  final String? customerIssuePhotoUrl;
  final double? addressLatitude;
  final double? addressLongitude;
  final String? variantTitle;
  final String? serviceUnitLabel;
  final DateTime? scheduledAt;
  final String? serviceAddress;
  final String? bookingNotes;
  final int expectedDurationMinutes;
  final List<Map<String, dynamic>> orderServices;
  final Map<String, dynamic> customerAnswers;
  final List<Map<String, dynamic>> formResponses;
  final List<Map<String, dynamic>> addons;
  final int quantity;
  final double? workerPayout;
  final int? baseDistanceKm;
  final int? distanceMeters;
  final int eligibleRewardJobs;
  final bool requiresOnline;
  final bool canAccept;
  final bool canDecline;
  final bool canWithdraw;

  WorkerOffer({
    required this.id,
    required this.bookingId,
    this.cancelled = false,
    required this.status,
    required this.statusDisplay,
    required this.offeredAt,
    this.alertCount = 1,
    this.lastAlertAt,
    this.expiresAt,
    this.workerName,
    this.workerPhone,
    this.serviceTitle,
    this.customerName,
    this.customerReputation = const {},
    this.serviceDescription,
    this.serviceMaterialRequirements = const [],
    this.serviceImageUrl,
    this.customerIssuePhotoUrl,
    this.addressLatitude,
    this.addressLongitude,
    this.variantTitle,
    this.serviceUnitLabel,
    this.scheduledAt,
    this.serviceAddress,
    this.bookingNotes,
    this.expectedDurationMinutes = 60,
    this.orderServices = const [],
    this.customerAnswers = const {},
    this.formResponses = const [],
    this.addons = const [],
    this.quantity = 1,
    this.workerPayout,
    this.baseDistanceKm,
    this.distanceMeters,
    this.eligibleRewardJobs = 0,
    this.requiresOnline = false,
    required this.canAccept,
    required this.canDecline,
    required this.canWithdraw,
  });

  String get currentStatus {
    final deadline = expiresAt ?? scheduledAt;
    if (status == pending && deadline != null && !deadline.isAfter(DateTime.now())) {
      return expired;
    }
    return status;
  }

  factory WorkerOffer.fromMap(Map<String, dynamic> map) {
    return WorkerOffer(
      id: map['id'] as int,
      bookingId: map['booking'] as int,
      cancelled: map['booking_status'] == 'cancelled' && map['status'] == withdrawn,
      status: map['status'] as String? ?? '',
      statusDisplay: map['status_display'] as String? ?? '',
      offeredAt: DateTime.parse(map['offered_at'] as String),
      alertCount: int.tryParse('${map['alert_count']}') ?? 1,
      lastAlertAt: DateTime.tryParse(map['last_alert_at']?.toString() ?? ''),
      expiresAt: map['expires_at'] != null ? DateTime.parse(map['expires_at'] as String) : null,
      workerName: map['worker_name'] as String?,
      workerPhone: map['worker_phone'] as String?,
      serviceTitle: map['service_title'] as String?,
      customerName: map['customer_name'] as String?,
      customerReputation: Map<String, dynamic>.from(map['customer_reputation'] as Map? ?? {}),
      serviceDescription: map['service_description'] as String?,
      serviceMaterialRequirements: ((map['service_material_requirements'] ?? map['material_requirements'] ?? map['required_materials']) as List? ?? [])
          .map((item) => item.toString()).toList(),
      serviceImageUrl: map['service_image_url'] as String?,
      customerIssuePhotoUrl: map['customer_issue_photo_url'] as String?,
      addressLatitude: double.tryParse(map['address_latitude']?.toString() ?? ''),
      addressLongitude: double.tryParse(map['address_longitude']?.toString() ?? ''),
      variantTitle: map['variant_title'] as String?,
      serviceUnitLabel: map['service_unit_label']?.toString(),
      scheduledAt: map['scheduled_at'] != null ? DateTime.parse(map['scheduled_at'] as String) : null,
      serviceAddress: map['service_address'] as String?,
      bookingNotes: map['appointment_group_message']?.toString().trim().isNotEmpty == true
          ? map['appointment_group_message'].toString() : map['booking_notes'] as String?,
      expectedDurationMinutes: int.tryParse(map['expected_duration_minutes']?.toString() ?? '') ?? 60,
      orderServices: (map['order_services'] as List? ?? [])
          .whereType<Map>()
          .map((item) => Map<String, dynamic>.from(item))
          .toList(),
      customerAnswers: Map<String, dynamic>.from(map['customer_answers'] as Map? ?? {}),
      formResponses: (map['form_responses'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)).toList(),
      addons: (map['addons'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)).toList(),
      quantity: int.tryParse(map['quantity']?.toString() ?? '1') ?? 1,
      workerPayout: double.tryParse(map['worker_payout']?.toString() ?? ''),
      baseDistanceKm: map['base_distance_km'] as int?,
      distanceMeters: int.tryParse('${map['distance_meters']}'),
      eligibleRewardJobs: int.tryParse('${map['eligible_reward_jobs']}') ?? 0,
      requiresOnline: map['requires_online'] == true,
      canAccept: map['can_accept'] as bool? ?? false,
      canDecline: map['can_decline'] as bool? ?? false,
      canWithdraw: map['can_withdraw'] as bool? ?? false,
    );
  }
}

class WorkerJob {
  final int id;
  final int bookingId;
  final String status;
  final String serviceTitle;
  final String customerName;
  final String? address;
  final DateTime scheduledAt;
  final DateTime? dropScheduledAt;
  final double amount;
  final DateTime? assignedAt;

  WorkerJob({
    required this.id,
    required this.bookingId,
    required this.status,
    required this.serviceTitle,
    required this.customerName,
    this.address,
    required this.scheduledAt,
    this.dropScheduledAt,
    required this.amount,
    this.assignedAt,
  });

  factory WorkerJob.fromMap(Map<String, dynamic> map) {
    return WorkerJob(
      id: map['id'],
      bookingId: map['booking_id'],
      status: map['status'] ?? '',
      serviceTitle: map['service_title'] ?? '',
      customerName: map['customer_name'] ?? '',
      address: map['address'],
      scheduledAt: DateTime.parse(map['scheduled_at']),
      dropScheduledAt: map['drop_scheduled_at'] != null ? DateTime.parse(map['drop_scheduled_at']) : null,
      amount: double.tryParse(map['amount'].toString()) ?? 0.0,
      assignedAt: map['assigned_at'] != null ? DateTime.parse(map['assigned_at']) : null,
    );
  }
}

class WorkerAssignmentDetail {
  final int assignmentId;
  final int bookingId;
  final String bookingIdStr;
  final String status;
  final String serviceTitle;
  final String customerName;
  final List<String> requiredMaterials;
  final String? customerPhone;
  final bool customerContactAvailable;
  final DateTime? customerContactAvailableAt;
  final double? addressLatitude;
  final double? addressLongitude;
  final String? address;
  final DateTime scheduledAt;
  final DateTime? dropScheduledAt;
  final double amount;
  final double? workerPayout;
  final int eligibleRewardJobs;
  final String? paymentLabel;
  final Map<String, dynamic> cashCollection;
  final Map<String, dynamic> earningBreakdown;
  final List<Map<String, dynamic>> extraEarnings;
  final String? notes;
  final String? issuePhotoUrl;
  final String? workerNotes;
  final List<Map<String, dynamic>> formResponses;
  final Map<String, dynamic> customerAnswers;
  final String? variantTitle;
  final String? serviceUnitLabel;
  final int quantity;
  final List<Map<String, dynamic>> addons;
  final String bookingMode;
  final String pricingType;
  final Map<String, dynamic>? quote;
  final List<Map<String, dynamic>> inspectionOptions;
  final bool canSubmitQuote;
  final List<Map<String, dynamic>> extraWorkRequests;
  final List<Map<String, dynamic>> workEvidence;
  final Map<String, dynamic>? recurringVisit;
  final Map<String, dynamic>? reworkCase;
  final WorkerAssignmentInfo assignment;

  WorkerAssignmentDetail({
    required this.assignmentId,
    required this.bookingId,
    required this.bookingIdStr,
    required this.status,
    required this.serviceTitle,
    required this.customerName,
    this.requiredMaterials = const [],
    this.customerPhone,
    this.customerContactAvailable = false,
    this.customerContactAvailableAt,
    this.addressLatitude,
    this.addressLongitude,
    this.address,
    required this.scheduledAt,
    this.dropScheduledAt,
    required this.amount,
    this.workerPayout,
    this.eligibleRewardJobs = 0,
    this.paymentLabel,
    this.cashCollection = const {},
    this.earningBreakdown = const {},
    this.extraEarnings = const [],
    this.notes,
    this.issuePhotoUrl,
    this.workerNotes,
    required this.formResponses,
    this.customerAnswers = const {},
    this.variantTitle,
    this.serviceUnitLabel,
    this.quantity = 1,
    this.addons = const [],
    this.bookingMode = 'scheduled',
    this.pricingType = 'fixed',
    this.quote,
    this.inspectionOptions = const [],
    this.canSubmitQuote = false,
    this.extraWorkRequests = const [],
    this.workEvidence = const [],
    this.recurringVisit,
    this.reworkCase,
    required this.assignment,
  });

  factory WorkerAssignmentDetail.fromMap(Map<String, dynamic> map) {
    return WorkerAssignmentDetail(
      assignmentId: map['id'] as int,
      bookingId: map['booking_id'] as int,
      bookingIdStr: map['id'].toString(),
      status: map['status'] ?? '',
      serviceTitle: map['service_title'] ?? '',
      customerName: map['customer_name'] ?? '',
      requiredMaterials: ((map['required_materials'] ?? map['material_requirements'] ?? map['service_material_requirements']) as List? ?? [])
          .map((item) => item.toString()).toList(),
      customerPhone: map['customer_phone']?.toString(),
      customerContactAvailable: map['customer_contact_available'] == true,
      customerContactAvailableAt: map['customer_contact_available_at'] != null ? DateTime.parse(map['customer_contact_available_at']) : null,
      addressLatitude: double.tryParse(map['address_latitude']?.toString() ?? ''),
      addressLongitude: double.tryParse(map['address_longitude']?.toString() ?? ''),
      address: map['address'],
      scheduledAt: DateTime.parse(map['scheduled_at']),
      dropScheduledAt: map['drop_scheduled_at'] != null ? DateTime.parse(map['drop_scheduled_at']) : null,
      amount: double.tryParse(map['amount'].toString()) ?? 0.0,
      eligibleRewardJobs: int.tryParse('${map['eligible_reward_jobs']}') ?? 0,
      workerPayout: double.tryParse(map['worker_payout']?.toString() ?? ''),
      paymentLabel: map['payment_label']?.toString(),
      earningBreakdown: Map<String, dynamic>.from(map['earning_breakdown'] as Map? ?? const {}),
      extraEarnings: (map['extra_earnings'] as List? ?? const []).whereType<Map>()
          .map((row) => Map<String, dynamic>.from(row)).toList(),
      cashCollection: Map<String, dynamic>.from(map['cash_collection'] as Map? ?? const {}),
      notes: map['notes'],
      issuePhotoUrl: map['issue_photo_url']?.toString(),
      workerNotes: map['worker_notes'],
      formResponses: (map['form_responses'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)).toList(),
      customerAnswers: Map<String, dynamic>.from(map['customer_answers'] as Map? ?? {}),
      variantTitle: map['variant_title']?.toString(),
      serviceUnitLabel: map['service_unit_label']?.toString(),
      quantity: int.tryParse(map['quantity']?.toString() ?? '1') ?? 1,
      addons: (map['addons'] as List? ?? []).map((e) => Map<String, dynamic>.from(e)).toList(),
      bookingMode: map['booking_mode']?.toString() ?? 'scheduled',
      pricingType: map['pricing_type']?.toString() ?? 'fixed',
      quote: map['quote'] is Map ? Map<String, dynamic>.from(map['quote']) : null,
      inspectionOptions: (map['inspection_options'] as List? ?? []).whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList(),
      canSubmitQuote: map['can_submit_quote'] == true,
      extraWorkRequests: (map['extra_work_requests'] as List? ?? []).whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList(),
      workEvidence: (map['work_evidence'] as List? ?? []).whereType<Map>().map((item) => Map<String, dynamic>.from(item)).toList(),
      recurringVisit: map['recurring_visit'] is Map ? Map<String, dynamic>.from(map['recurring_visit']) : null,
      reworkCase: map['rework_case'] is Map ? Map<String, dynamic>.from(map['rework_case']) : null,
      assignment: WorkerAssignmentInfo.fromMap(map['assignment']),
    );
  }
}

class WorkerAssignmentInfo {
  final DateTime? assignedAt;
  final DateTime? acceptedAt;
  final DateTime? arrivedAt;
  final DateTime? startedAt;
  final DateTime? completedAt;
  final bool locationSharingEnabled;

  WorkerAssignmentInfo({
    this.assignedAt,
    this.acceptedAt,
    this.arrivedAt,
    this.startedAt,
    this.completedAt,
    this.locationSharingEnabled = false,
  });

  factory WorkerAssignmentInfo.fromMap(Map<String, dynamic> map) {
    return WorkerAssignmentInfo(
      assignedAt: map['assigned_at'] != null ? DateTime.parse(map['assigned_at']) : null,
      acceptedAt: map['accepted_at'] != null ? DateTime.parse(map['accepted_at']) : null,
      arrivedAt: map['arrived_at'] != null ? DateTime.parse(map['arrived_at']) : null,
      startedAt: map['started_at'] != null ? DateTime.parse(map['started_at']) : null,
      completedAt: map['completed_at'] != null ? DateTime.parse(map['completed_at']) : null,
      locationSharingEnabled: map['location_sharing_enabled'] == true,
    );
  }

  String get statusDisplay {
    if (completedAt != null) return 'Completed';
    if (startedAt != null) return 'In Progress';
    if (acceptedAt != null) return 'Accepted';
    if (assignedAt != null) return 'Assigned';
    return 'Pending';
  }
}