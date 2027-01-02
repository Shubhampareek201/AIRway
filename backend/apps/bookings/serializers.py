from rest_framework import serializers
from decimal import Decimal
from datetime import date
import re
from django.utils import timezone

from .models import (
    Booking,
    BookingAddOn,
    BookingFormResponse,
    BookingStatusHistory,
    BookingAssignment,
    BookingQuote,
    Order,
    OrderItem,
)
from .services import check_slot_availability, check_service_available, create_worker_offers_for_booking, SlotConflictError, ServiceUnavailableError
from apps.catalog.models import Service, ServiceVariant, AddOn, FormField
from apps.catalog.pricing import service_booking_ready
from apps.catalog.form_rules import visible_form_fields
from apps.catalog.audience import validate_beauty_audience
from apps.accounts.models import Address
from apps.workers.eligibility import required_worker_gender_for_booking, mask_personal_contact_details
from apps.notifications.models import Notification

 
def _is_valid_iso_date(value):
    """Accept only real calendar dates in YYYY-MM-DD format."""
    if not isinstance(value, str) or not re.fullmatch(r"\d{4}-\d{2}-\d{2}", value):
        return False
    try:
        return date.fromisoformat(value).isoformat() == value
    except ValueError:
        return False



class BookingAddOnSerializer(serializers.ModelSerializer):
    addon_title = serializers.CharField(source="addon.title", read_only=True)
    addon_title_hi = serializers.CharField(source="addon.title_hi", read_only=True)

    class Meta:
        model = BookingAddOn
        fields = ["id", "addon", "addon_title", "addon_title_hi", "quantity", "unit_price", "total_price"]
        read_only_fields = ["unit_price", "total_price"]


class BookingFormResponseSerializer(serializers.ModelSerializer):
    field_key = serializers.CharField(source="form_field.key", read_only=True)
    field_label = serializers.CharField(source="form_field.label", read_only=True)
    field_label_hi = serializers.CharField(source="form_field.label_hi", read_only=True)
    field_type = serializers.CharField(source="form_field.field_type", read_only=True)
    field_options = serializers.JSONField(source="form_field.options", read_only=True)
    value = serializers.SerializerMethodField()
    photo_url = serializers.SerializerMethodField()

    class Meta:
        model = BookingFormResponse
        fields = ["id", "form_field", "field_key", "field_label", "field_label_hi", "field_type", "field_options", "value", "photo_url"]
        read_only_fields = ["form_field"]

    def get_value(self, obj):
        if obj.form_field.field_type == "photo":
            photo_map = (obj.booking.customer_answers or {}).get("_airway_form_photos", {})
            return "Photo attached" if isinstance(photo_map, dict) and photo_map.get(obj.form_field.key) else None
        return obj.value

    def get_photo_url(self, obj):
        if obj.form_field.field_type != "photo":
            return None
        photo_map = (obj.booking.customer_answers or {}).get("_airway_form_photos", {})
        if not isinstance(photo_map, dict) or not photo_map.get(obj.form_field.key):
            return None
        request = self.context.get("request")
        path = f"/api/v1/bookings/issue-photos/{obj.booking_id}/?field_key={obj.form_field.key}"
        return request.build_absolute_uri(path) if request else path


class BookingStatusHistorySerializer(serializers.ModelSerializer):
    changed_by_name = serializers.SerializerMethodField()

    class Meta:
        model = BookingStatusHistory
        fields = ["id", "from_status", "to_status", "changed_by", "changed_by_name", "note", "created_at"]

    def get_changed_by_name(self, obj):
        user = obj.changed_by
        if user is None:
            return "System"
        if user.name and user.name.strip():
            return user.name
        if user.is_staff:
            return "AIRway Support"
        if user.pk == obj.booking.customer_id:
            return "You"
        return "AIRway Professional"


class BookingAssignmentSerializer(serializers.ModelSerializer):
    worker_name = serializers.SerializerMethodField()
    worker_rating = serializers.SerializerMethodField()
    worker_photo = serializers.SerializerMethodField()

    class Meta:
        model = BookingAssignment
        fields = [
            "id", "worker", "worker_name", "worker_rating", "worker_photo",
            "assigned_at", "accepted_at", "started_at", "completed_at"
        ]

    def get_worker_name(self, obj):
        user = obj.worker.user
        return user.name or "AIRway Professional"

    def get_worker_rating(self, obj):
        return float(obj.worker.rating_avg) if obj.worker.rating_avg else None

    def get_worker_photo(self, obj):
        from apps.workers.models import WorkerDocument
        if obj.worker.status != obj.worker.Status.APPROVED:
            return None
        photo = obj.worker.documents.filter(
            doc_type=WorkerDocument.DocumentType.PHOTO,
            status=WorkerDocument.Status.VERIFIED,
        ).order_by("-created_at", "-id").first()
        if not photo:
            return None
        try:
            request = self.context.get("request")
            return request.build_absolute_uri(photo.file.url) if request else photo.file.url
        except Exception:
            return None


class BookingCreateSerializer(serializers.ModelSerializer):
    addon_ids = serializers.ListField(
        child=serializers.IntegerField(),
        write_only=True,
        required=False,
        help_text="List of AddOn IDs to include"
    )
    form_responses = serializers.DictField(
        child=serializers.JSONField(),
        write_only=True,
        required=False,
        help_text="Dict of form_field_key -> value"
    )
    address_id = serializers.IntegerField(write_only=True)
    category_answers = serializers.DictField(required=False, write_only=True)
    quantity = serializers.IntegerField(required=False, min_value=1, max_value=10000, write_only=True, default=1)

    class Meta:
        model = Booking
        fields = [
            "id", "service", "variant", "booking_mode", "scheduled_at", "drop_scheduled_at",
            "address_id", "addon_ids", "form_responses", "category_answers", "quantity", "notes"
        ]
        read_only_fields = ["id"]

    def validate(self, attrs):
        service = attrs["service"]
        variant = attrs.get("variant")
        booking_mode = attrs.get("booking_mode", Booking.BookingMode.SCHEDULED)
        quantity = attrs.get("quantity", 1)
        scheduled_at = attrs.get("scheduled_at")
        drop_scheduled_at = attrs.get("drop_scheduled_at")
        address_id = attrs["address_id"]

        # Validate variant belongs to service
        if variant and variant.service != service:
            raise serializers.ValidationError({"variant": "Variant does not belong to this service."})
        category_answers = attrs.get("category_answers", {})
        if not isinstance(category_answers, dict):
            raise serializers.ValidationError({"category_answers": "Answers must be an object."})
        private_photo_keys = {"_airway_issue_photo", "_airway_form_photos"}
        if private_photo_keys.intersection(category_answers) and not self.context.get("allow_issue_photo_metadata"):
            raise serializers.ValidationError({
                "category_answers": "Private photo metadata is managed by AIRway and cannot be supplied directly."
            })
        form_photo_metadata = category_answers.get("_airway_form_photos", {})
        if not isinstance(form_photo_metadata, dict):
            raise serializers.ValidationError({
                "category_answers": "Private form photo metadata is invalid."
            })
        try:
            validate_beauty_audience(service, category_answers)
            required_gender = required_worker_gender_for_booking(service, category_answers)
            from .repeat_preferences import validate_repeat_preference
            validate_repeat_preference(self.context["request"].user, service, category_answers)
        except ValueError as exc:
            raise serializers.ValidationError({"category_answers": str(exc)})
        if variant and isinstance(category_answers, dict):
            required_attributes = variant.attributes or {}
            if any(category_answers.get(key) != value for key, value in required_attributes.items()):
                raise serializers.ValidationError({
                    "variant": "This package does not match the selected service details."
                })

        if not service_booking_ready(service, variant):
            raise serializers.ValidationError({
                "service": "This service is not ready for booking yet. AIRway is confirming its price."
            })
        if service.pricing_type in (Service.PricingType.FIXED, Service.PricingType.PER_UNIT):
            if variant is None or variant.price <= 0:
                raise serializers.ValidationError({"variant": "Choose a package or unit rate with a confirmed price."})
        quantity_limit = 10000 if service.pricing_type == Service.PricingType.PER_UNIT else 20
        if quantity > quantity_limit:
            label = service.unit_label or "units"
            raise serializers.ValidationError({
                "quantity": f"Quantity must be between 1 and {quantity_limit} {label}."
            })

        # Validate booking mode matches service
        if booking_mode != service.booking_mode:
            raise serializers.ValidationError({"booking_mode": f"This service only supports {service.get_booking_mode_display()} booking."})

        # Validate scheduled_at is in future
        if scheduled_at and scheduled_at <= timezone.now():
            raise serializers.ValidationError({"scheduled_at": "Scheduled time must be in the future."})

        # Mode-specific validations
        if booking_mode == Booking.BookingMode.PICKUP_DROP:
            if not drop_scheduled_at:
                raise serializers.ValidationError({"drop_scheduled_at": "Drop time is required for Pickup & Drop booking."})
            if drop_scheduled_at <= scheduled_at:
                raise serializers.ValidationError({"drop_scheduled_at": "Drop time must be after pickup time."})
        else:
            if drop_scheduled_at:
                raise serializers.ValidationError({"drop_scheduled_at": "Drop time only allowed for Pickup & Drop booking."})

        # Validate address belongs to user and is active
        user = self.context["request"].user
        try:
            address = Address.objects.select_related("zone__city").get(
                pk=address_id, user=user, deleted_at__isnull=True
            )
            if address.latitude is None or address.longitude is None:
                raise serializers.ValidationError({
                    "address_id": "This saved address has no confirmed map pin. Please edit the address and confirm its location."
                })
            old_zone_id = address.zone_id
            try:
                check_service_available(service=service, address=address, audience="all")
            except ServiceUnavailableError as e:
                raise serializers.ValidationError({"service": str(e)})
            attrs["_address"] = address
            if old_zone_id != address.zone_id:
                attrs["_resolved_zone"] = address.zone
        except Address.DoesNotExist:
            raise serializers.ValidationError({"address_id": "Invalid address."})

        # Validate slot availability
        try:
            duration = variant.duration_minutes if variant else service.duration_minutes
            check_slot_availability(
                service=service, address=address,
                scheduled_at=scheduled_at,
                duration_minutes=(duration or 60) * (
                    1 if service.pricing_type == Service.PricingType.PER_UNIT else quantity
                ),
                booking_mode=booking_mode,
                drop_scheduled_at=drop_scheduled_at,
                worker_capacity=True,
                required_tasks=variant.included_tasks if variant else [],
                required_gender=required_gender,
            )
        except SlotConflictError as e:
            raise serializers.ValidationError({"detail": str(e)})

        from apps.bookings.services import has_eligible_worker_for_slot
        duration = variant.duration_minutes if variant else service.duration_minutes
        if not has_eligible_worker_for_slot(
            service=service, required_tasks=variant.included_tasks if variant else [],
            address=address,
            scheduled_at=scheduled_at,
            duration_minutes=(duration or 60) * (
                1 if service.pricing_type == Service.PricingType.PER_UNIT else quantity
            ),
            required_gender=required_gender,
            drop_scheduled_at=drop_scheduled_at if booking_mode == Booking.BookingMode.PICKUP_DROP else None,
            exclude_customer_id=user.id,
        ):
            if not required_gender:
                raise serializers.ValidationError({"scheduled_at": "No professional within 40 km is available for this time. Please choose another slot."})
            preference_can_change = (
                category_answers.get("professional_preference") == "female"
                and not service.requires_female_worker
            )
            message = (
                "No female professional is available for this time slot. "
                "Please choose another time or change the preference to No preference."
                if preference_can_change
                else "No female professional is available for this service at the selected time. Please choose another time."
            )
            raise serializers.ValidationError({"category_answers": message})

        # Validate addons belong to service
        addon_ids = attrs.get("addon_ids", [])
        if addon_ids:
            valid_addon_ids = set(AddOn.objects.filter(service=service).values_list("id", flat=True))
            invalid = set(addon_ids) - valid_addon_ids
            if invalid:
                raise serializers.ValidationError({"addon_ids": f"Invalid addon IDs: {invalid}"})

        # Category-level choices are already answered before service selection.
        # Validate overlapping select values against DB options, then avoid asking twice.
        service_fields = list(service.form_fields.filter(is_active=True))
        for key, answer in category_answers.items():
            matching_field = next((field for field in service_fields if field.key == key), None)
            if matching_field is None:
                continue
            if matching_field.field_type == FormField.FieldType.SELECT:
                allowed_values = set()
                for option in matching_field.options or []:
                    option_value = (
                        option.get("value", option.get("label"))
                        if isinstance(option, dict) else option
                    )
                    if option_value is not None:
                        allowed_values.add(str(option_value))
                if str(answer) not in allowed_values:
                    raise serializers.ValidationError({
                        "category_answers": f"Choose a valid {matching_field.label.lower()} for this service."
                    })

        # Validate every active configured field, including required answers
        # omitted by the client. Never trust client-side form validation alone.
        form_responses = attrs.get("form_responses", {})
        if not isinstance(form_responses, dict):
            raise serializers.ValidationError({"form_responses": "Answers must be an object."})
        field_map = {field.key: field for field in service_fields}
        if set(form_responses) - set(field_map):
            raise serializers.ValidationError({"form_responses": "Unknown form field supplied."})
        try:
            visible_fields = visible_form_fields(
                [field for field in service_fields if field.key not in category_answers],
                category_answers=category_answers, form_answers=form_responses
            )
        except ValueError:
            raise serializers.ValidationError({
                "form_responses": "This service has an invalid question configuration. Please contact support."
            })
        visible_keys = {field.key for field in visible_fields}
        if set(form_responses) - visible_keys:
            raise serializers.ValidationError({
                "form_responses": "An answer was supplied for a question that is not applicable."
            })
        for field in visible_fields:
            value = form_responses.get(field.key)
            if field.is_required and value in (None, ""):
                raise serializers.ValidationError({
                    "form_responses": f"Field '{field.label}' is required."
                })
            if field.field_type == FormField.FieldType.PHOTO:
                stored_photo = form_photo_metadata.get(field.key)
                if field.is_required and not stored_photo:
                    raise serializers.ValidationError({
                        "form_responses": f"Upload a photo for '{field.label}'."
                    })
                if value not in (None, "", "uploaded") and not stored_photo:
                    raise serializers.ValidationError({
                        "form_responses": f"Photo for '{field.label}' must be uploaded through AIRway."
                    })
                continue
            if value in (None, ""):
                continue
            if field.field_type == FormField.FieldType.DATE and not _is_valid_iso_date(value):
                raise serializers.ValidationError({
                    "form_responses": f"Enter a valid date (YYYY-MM-DD) for {field.label}."
                })
            if field.field_type == FormField.FieldType.SELECT:
                allowed_values = set()
                for option in (field.options or []):
                    option_value = (
                        option.get("value", option.get("label"))
                        if isinstance(option, dict) else option
                    )
                    if option_value is not None:
                        allowed_values.add(str(option_value))
                if str(value) not in allowed_values:
                    raise serializers.ValidationError({
                        "form_responses": f"Choose a valid option for {field.label}."
                    })
            if field.field_type == FormField.FieldType.NUMBER:
                try:
                    Decimal(str(value))
                except (ArithmeticError, TypeError, ValueError):
                    raise serializers.ValidationError({
                        "form_responses": f"Enter a valid number for {field.label}."
                    })

        return attrs

    def create(self, validated_data):
        addon_ids = validated_data.pop("addon_ids", [])
        form_responses = validated_data.pop("form_responses", {})
        category_answers = validated_data.pop("category_answers", {})
        quantity = validated_data.pop("quantity", 1)
        address = validated_data.pop("_address")
        resolved_zone = validated_data.pop("_resolved_zone", None)
        if resolved_zone is not None:
            address.zone = resolved_zone
            address.save(update_fields=["zone", "updated_at"])
        user = self.context["request"].user

        variant = validated_data.get("variant")
        service = validated_data["service"]
        booking_mode = validated_data["booking_mode"]

        # Build pricing snapshot
        pricing = {}

        # Variant price
        variant_price = 0
        if variant:
            variant_price = variant.price
            pricing["variant"] = {
                "id": variant.id,
                "title": variant.title,
                "title_hi": variant.title_hi,
                "price": str(variant.price),
                "mrp": str(variant.mrp),
                "discount_percent": variant.discount_percent,
            }
        elif service.pricing_type == Service.PricingType.FIXED:
            # For fixed price services without variant, use a base price (could be from a default variant)
            # For now, we'll require a variant for fixed price services
            pass

        pricing["variant_price"] = str(variant_price)

        # Addon prices
        addon_prices = []
        addon_total = Decimal("0.00")
        selected_addons = []
        for addon_id in addon_ids:
            addon = AddOn.objects.get(pk=addon_id)
            selected_addons.append(addon)
            addon_prices.append({
                "id": addon.id,
                "title": addon.title,
                "title_hi": addon.title_hi,
                "price": str(addon.price),
                "mrp": str(addon.mrp),
                "discount_percent": addon.discount_percent,
            })
            addon_total += addon.price

        pricing["addons"] = addon_prices
        pricing["addon_total"] = str(addon_total)

        # Visit fee for inspection
        visit_fee = service.visit_fee if booking_mode == Booking.BookingMode.INSPECTION else 0
        pricing["visit_fee"] = str(visit_fee)
        if booking_mode == Booking.BookingMode.INSPECTION:
            pricing["inspection_fee_credit_model"] = "visit_fee_credit_v1"

        # Package and add-ons scale with quantity; inspection is one visit
        # for the booking and must be charged only once.
        from decimal import ROUND_HALF_UP
        unit_subtotal = Decimal(str(variant_price)) + Decimal(str(addon_total))
        subtotal = (unit_subtotal * quantity) + Decimal(str(visit_fee))
        tax_rate = Decimal(str(service.tax_rate))
        tax = (subtotal * tax_rate / Decimal("100")).quantize(
            Decimal("0.01"), rounding=ROUND_HALF_UP
        )
        total = subtotal + tax

        from apps.catalog.finance import calculate_worker_payout
        worker_payout = calculate_worker_payout(
            service=service,
            variant=variant,
            addon_rows=[(addon, 1) for addon in selected_addons],
            quantity=quantity,
            booking_mode=booking_mode,
        )
        worker_payout_snapshot = (
            {
                "pricing_model": "fixed_service_payout_v1",
                "total": str(worker_payout) if worker_payout is not None else None,
                "configured": worker_payout is not None,
                "materials": service.material_requirements or [],
                "currency": "INR",
            }
            if booking_mode == Booking.BookingMode.INSPECTION
            or service.pricing_type != Service.PricingType.QUOTE
            else {}
        )

        pricing["quantity"] = quantity
        pricing["unit_subtotal"] = str(unit_subtotal)
        pricing["subtotal"] = str(subtotal)
        pricing["tax"] = str(tax)
        pricing["tax_rate"] = str(tax_rate)
        pricing["total"] = str(total)
        pricing["currency"] = "INR"

        validated_data["customer"] = user
        validated_data["address"] = address
        if not self.context.get("defer_worker_dispatch"):
            from .cancellation import current_terms
            pricing["cancellation_policy_v1"] = current_terms()
        from apps.catalog.models import public_quality_policy
        pricing["quality_policy_v1"] = public_quality_policy(service)
        validated_data["pricing_snapshot"] = pricing
        validated_data["worker_payout_snapshot"] = worker_payout_snapshot
        validated_data["customer_answers"] = category_answers

        booking = Booking.objects.create(**validated_data)

        # Single-service bookings use the same staged parent-order lifecycle.
        # Cart checkout defers this because it creates one parent order for all
        # service lines after each booking has been saved.
        if not self.context.get("defer_worker_dispatch"):
            total = Decimal(str(pricing["total"]))
            subtotal_amount = Decimal(str(pricing["subtotal"]))
            tax_amount = Decimal(str(pricing["tax"]))
            order = Order.objects.create(
                customer=user, address=address, subtotal=subtotal_amount,
                tax_amount=tax_amount, total_amount=total,
                metadata={"checkout_source": "single_booking"},
            )
            OrderItem.objects.create(
                order=order, booking=booking, quantity=quantity,
                service_snapshot={
                    "service_id": service.pk, "service_title": service.title,
                    "variant_id": variant.pk if variant else None,
                    "variant_title": variant.title if variant else "",
                },
                pricing_snapshot=pricing, line_subtotal=subtotal_amount,
                tax_amount=tax_amount, line_total=total,
            )

        # Create BookingAddOn entries
        for addon_id in addon_ids:
            addon = AddOn.objects.get(pk=addon_id)
            BookingAddOn.objects.create(
                booking=booking,
                addon=addon,
                quantity=1,
                unit_price=addon.price,
                total_price=addon.price,
            )

        # Create BookingFormResponse entries
        for key, value in form_responses.items():
            field = FormField.objects.get(service=service, key=key)
            BookingFormResponse.objects.create(
                booking=booking,
                form_field=field,
                value=value,
            )

        # Create initial status history
        BookingStatusHistory.objects.create(
            booking=booking,
            from_status="",
            to_status=Booking.Status.PENDING,
            changed_by=user,
            note="Booking created",
        )

        # Defer checkout dispatch until every order line has been persisted.
        # Dispatch is triggered only by the server-verified advance payment.
        offers = []

        # Notify customer about offers
        if offers:
            Notification.objects.create(
                user=user,
                type=Notification.Type.BOOKING_CONFIRMED,
                title="Booking Request Submitted",
                body=f"Your booking for {service.title} has been submitted. We're finding a worker.",
                channel=Notification.Channel.IN_APP,
                data={"booking_id": booking.id, "offers_sent": len(offers)},
            )

        return booking


def customer_quote_lines(lines):
    """Expose the customer estimate without the professional's internal payout."""
    return [
        {key: value for key, value in row.items() if not key.startswith("worker_payout")}
        if isinstance(row, dict) else row
        for row in (lines or [])
    ]


def customer_pricing_snapshot(snapshot):
    data = dict(snapshot or {})
    if "inspection_quote_items" in data:
        data["inspection_quote_items"] = customer_quote_lines(data["inspection_quote_items"])
    return data


class CustomerPricingField(serializers.Field):
    def to_representation(self, value):
        return customer_pricing_snapshot(value)



class BookingListSerializer(serializers.ModelSerializer):
    pricing_snapshot = CustomerPricingField(read_only=True)
    order_id = serializers.IntegerField(source="order_item.order_id", read_only=True)
    customer_answers = serializers.SerializerMethodField()
    service_title = serializers.CharField(source="service.title", read_only=True)
    service_unit_label = serializers.CharField(source="service.unit_label", read_only=True)
    service_image = serializers.SerializerMethodField()
    variant_title = serializers.CharField(source="variant.title", read_only=True)
    address_label = serializers.CharField(source="address.label", read_only=True)
    address_full = serializers.CharField(source="address.full_address", read_only=True)
    status_display = serializers.CharField(source="get_status_display", read_only=True)

    class Meta:
        model = Booking
        fields = [
            "id", "order_id", "service", "service_title", "service_unit_label", "service_image", "variant_title",
            "booking_mode", "scheduled_at", "status", "status_display", "service_expired", "visit_overdue",
            "address_label", "address_full", "pricing_snapshot",
            "customer_answers", "completed_at", "created_at"
        ]

    def get_customer_answers(self, obj):
        answers = dict(obj.customer_answers or {})
        answers.pop("_airway_issue_photo", None)
        answers.pop("_airway_form_photos", None)
        return answers

    def get_service_image(self, obj):
        if obj.service.image:
            request = self.context.get("request")
            if request:
                return request.build_absolute_uri(obj.service.image.url)
        return None


class BookingDetailSerializer(serializers.ModelSerializer):
    pricing_snapshot = CustomerPricingField(read_only=True)
    customer_answers = serializers.SerializerMethodField()
    order_id = serializers.IntegerField(source="order_item.order_id", read_only=True)
    service_title = serializers.CharField(source="service.title", read_only=True)
    service_title_hi = serializers.CharField(source="service.title_hi", read_only=True)
    service_unit_label = serializers.CharField(source="service.unit_label", read_only=True)
    service_image = serializers.SerializerMethodField()
    variant_title = serializers.CharField(source="variant.title", read_only=True)
    variant_title_hi = serializers.CharField(source="variant.title_hi", read_only=True)
    address_detail = serializers.SerializerMethodField()
    status_display = serializers.CharField(source="get_status_display", read_only=True)
    booking_mode_display = serializers.CharField(source="get_booking_mode_display", read_only=True)
    addons = BookingAddOnSerializer(many=True, read_only=True, source="booking_addons")
    form_responses = BookingFormResponseSerializer(many=True, read_only=True)
    status_history = BookingStatusHistorySerializer(many=True, read_only=True)
    assignment = BookingAssignmentSerializer(read_only=True)
    can_cancel = serializers.BooleanField(read_only=True)
    refunds = serializers.SerializerMethodField()
    quote = serializers.SerializerMethodField()
    recurring_visit = serializers.SerializerMethodField()

    class Meta:
        model = Booking
        fields = [
            "id", "order_id", "service", "service_title", "service_title_hi", "service_unit_label", "service_image",
            "variant", "variant_title", "variant_title_hi", "booking_mode", "booking_mode_display",
            "scheduled_at", "drop_scheduled_at", "status", "status_display", "service_expired", "visit_overdue",
            "address_detail", "pricing_snapshot", "notes", "worker_notes",
            "cancelled_at", "cancellation_reason", "completed_at",
            "addons", "form_responses", "customer_answers", "status_history", "assignment", "can_cancel",
            "refunds", "quote", "recurring_visit", "created_at", "updated_at"
        ]
        read_only_fields = fields

    def get_customer_answers(self, obj):
        answers = dict(obj.customer_answers or {})
        answers.pop("_airway_issue_photo", None)
        return answers

    def get_service_image(self, obj):
        if obj.service.image:
            request = self.context.get("request")
            if request:
                return request.build_absolute_uri(obj.service.image.url)
        return None

    def get_recurring_visit(self, obj):
        visit = getattr(obj, "recurring_wash_visit", None)
        if visit is None:
            return None
        return {
            "plan_id": visit.plan_id,
            "visit_id": visit.pk,
            "visit_number": visit.visit_number,
            "status": visit.status,
            "scheduled_at": visit.scheduled_at,
            "prepaid_amount": str(visit.prepaid_amount),
        }

    def get_quote(self, obj):
        quote = obj.quotes.order_by("-version").first()
        if quote is None:
            return None
        from apps.payments.stage_rules import inspection_advance
        _, inspection_credit = inspection_advance(getattr(obj, "order_item", None))
        return {
            "id": quote.id,
            "version": quote.version,
            "status": (
                "expired"
                if quote.status == BookingQuote.Status.PENDING_CUSTOMER
                and quote.expires_at and quote.expires_at <= timezone.now()
                else quote.status
            ),
            "line_items": customer_quote_lines(quote.line_items),
            "labour_amount": str(quote.labour_amount),
            "material_amount": str(quote.material_amount),
            "other_amount": str(quote.other_amount),
            "tax_amount": str(quote.tax_amount),
            "total_amount": str(quote.total_amount),
            "inspection_fee_credit": str(inspection_credit),
            "notes": quote.notes,
            "customer_response_note": quote.customer_response_note,
            "expires_at": quote.expires_at,
            "responded_at": quote.responded_at,
        }

    def get_refunds(self, obj):
        from apps.payments.models import PaymentRefund

        return [
            {
                "id": refund.pk,
                "amount": str(refund.amount),
                "wallet_amount": str(refund.wallet_amount),
                "gateway_amount": str(refund.gateway_amount),
                "status": refund.status,
                "reason": refund.reason,
                "failure_reason": refund.failure_reason,
                "created_at": refund.created_at,
                "processed_at": refund.processed_at,
            }
            for refund in PaymentRefund.objects.filter(booking=obj).order_by("created_at")
        ]

    def get_address_detail(self, obj):
        addr = obj.address
        return {
            "id": addr.id,
            "label": addr.label,
            "house_details": addr.house_details,
            "landmark": addr.landmark,
            "full_address": addr.full_address,
            "latitude": str(addr.latitude) if addr.latitude else None,
            "longitude": str(addr.longitude) if addr.longitude else None,
        }


class BookingAvailabilitySerializer(serializers.Serializer):
    """Serializer for checking booking slot availability."""
    service = serializers.IntegerField()
    scheduled_at = serializers.DateTimeField()
    drop_scheduled_at = serializers.DateTimeField(required=False, allow_null=True)
    variant_id = serializers.IntegerField(required=False, allow_null=True, write_only=True)
    booking_mode = serializers.CharField(required=False, default="scheduled")
    audience = serializers.CharField(required=False, default="all")
    address_id = serializers.IntegerField(min_value=1, write_only=True)
    quantity = serializers.IntegerField(required=False, min_value=1, max_value=10000, default=1)
    category_answers = serializers.DictField(required=False, default=dict)
    exclude_booking_id = serializers.IntegerField(required=False, min_value=1, write_only=True)

    def validate_scheduled_at(self, value):
        from django.utils import timezone
        if value <= timezone.now():
            raise serializers.ValidationError("Scheduled time must be in the future.")
        return value

    def validate(self, attrs):
        from apps.catalog.models import Service, ServiceVariant

        service = Service.objects.filter(pk=attrs.get("service")).first()
        if not service:
            raise serializers.ValidationError({"service": "Invalid service ID."})

        attrs["service_obj"] = service
        quantity = attrs.get("quantity", 1)
        quantity_limit = 10000 if service.pricing_type == Service.PricingType.PER_UNIT else 20
        if quantity > quantity_limit:
            raise serializers.ValidationError({"quantity": f"Quantity must not exceed {quantity_limit}."})
        variant = ServiceVariant.objects.filter(pk=attrs.get("variant_id"), is_active=True).first() if attrs.get("variant_id") else None
        if attrs.get("variant_id") and (variant is None or variant.service_id != service.id):
            raise serializers.ValidationError({"variant_id": "Choose an active package for this service."})
        if service.pricing_type == Service.PricingType.PER_UNIT and (
            variant is None or variant.price <= 0
        ):
            raise serializers.ValidationError({"variant_id": "Choose a priced unit rate for this service."})
        attrs["variant"] = variant

        booking_mode = attrs.get("booking_mode", "scheduled")
        if booking_mode != service.booking_mode:
            raise serializers.ValidationError({"booking_mode": "This service does not support the selected booking mode."})

        # Validate drop_scheduled_at is provided for pickup_drop mode
        if booking_mode == "pickup_drop" and not attrs.get("drop_scheduled_at"):
            raise serializers.ValidationError({"drop_scheduled_at": "Drop time is required for Pickup & Drop booking."})

        return attrs


class BookingCancelSerializer(serializers.Serializer):
    reason = serializers.CharField(required=False, allow_blank=True)

    def validate(self, attrs):
        booking = self.context["booking"]
        if not booking.can_cancel:
            raise serializers.ValidationError("This booking cannot be cancelled at its current status.")
        return attrs


class WorkerOfferListSerializer(serializers.ListSerializer):
    def to_representation(self, data):
        from apps.ratings.public import customer_reputations
        rows = list(data.all() if hasattr(data, "all") else data)
        self.child.reputations = customer_reputations(o.booking.customer_id for o in rows)
        return super().to_representation(rows)


class WorkerOfferSerializer(serializers.ModelSerializer):
    expires_at = serializers.DateTimeField(source="response_deadline", read_only=True)

    booking_status = serializers.CharField(source="booking.status", read_only=True)
    worker_name = serializers.CharField(source="worker.user.name", read_only=True)
    worker_phone = serializers.CharField(source="worker.user.phone", read_only=True)
    service_title = serializers.SerializerMethodField()
    customer_name = serializers.CharField(source="booking.customer.name", read_only=True)
    customer_reputation = serializers.SerializerMethodField()
    service_description = serializers.CharField(source="booking.service.description", read_only=True)
    service_material_requirements = serializers.JSONField(source="booking.service.material_requirements", read_only=True)
    service_image_url = serializers.SerializerMethodField()
    customer_issue_photo_url = serializers.SerializerMethodField()
    address_latitude = serializers.SerializerMethodField()
    address_longitude = serializers.SerializerMethodField()
    service_unit_label = serializers.CharField(source="booking.service.unit_label", read_only=True)
    variant_title = serializers.CharField(source="booking.variant.title", read_only=True, allow_null=True)
    scheduled_at = serializers.DateTimeField(source="booking.scheduled_at", read_only=True)
    service_address = serializers.SerializerMethodField()
    base_distance_km = serializers.SerializerMethodField()
    distance_meters = serializers.SerializerMethodField()
    eligible_reward_jobs = serializers.SerializerMethodField()
    booking_notes = serializers.SerializerMethodField()
    expected_duration_minutes = serializers.SerializerMethodField()
    customer_answers = serializers.SerializerMethodField()
    professional_preference = serializers.SerializerMethodField()
    form_responses = serializers.SerializerMethodField()
    addons = BookingAddOnSerializer(many=True, read_only=True, source="booking.booking_addons")
    quantity = serializers.SerializerMethodField()
    order_services = serializers.SerializerMethodField()
    order_id = serializers.SerializerMethodField()
    appointment_group_id = serializers.IntegerField(read_only=True, allow_null=True)
    appointment_group_message = serializers.SerializerMethodField()
    appointment_group_services = serializers.SerializerMethodField()
    worker_payout = serializers.SerializerMethodField()
    offered_at = serializers.DateTimeField(read_only=True)
    status_display = serializers.CharField(source="get_status_display", read_only=True)
    requires_online = serializers.SerializerMethodField()
    can_accept = serializers.SerializerMethodField()
    can_decline = serializers.SerializerMethodField()
    can_withdraw = serializers.SerializerMethodField()

    class Meta:
        list_serializer_class = WorkerOfferListSerializer
        model = __import__("apps.bookings.models", fromlist=["WorkerOffer"]).WorkerOffer
        fields = [
            "id", "booking", "order", "order_id", "order_services",
            "appointment_group_id", "appointment_group_message", "appointment_group_services",
            "batch_number", "worker_payout", "alert_count", "last_alert_at",
            "worker", "status", "status_display", "offered_at", "expires_at",
            "accepted_at", "responded_at", "booking_status", "worker_name",
            "worker_phone", "customer_name", "customer_reputation", "service_title", "service_description", "service_material_requirements", "service_image_url",
            "customer_issue_photo_url", "address_latitude", "address_longitude",
            "service_unit_label", "variant_title", "scheduled_at",
            "service_address", "base_distance_km", "distance_meters", "eligible_reward_jobs", "booking_notes", "expected_duration_minutes",
            "customer_answers", "professional_preference",
            "form_responses", "addons", "quantity", "requires_online", "can_accept", "can_decline",
            "can_withdraw",
        ]
        read_only_fields = fields

    def get_customer_reputation(self, obj):
        from apps.ratings.public import customer_reputation_summary
        if hasattr(self, "reputations"):
            return self.reputations[obj.booking.customer_id]
        return customer_reputation_summary(obj.booking.customer)

    def _active_group(self, obj):
        # Reuse the page's prefetched lines for both service lists, pay, title
        # and eligibility. One-off dispatch and acceptance still read fresh rows.
        group = obj.appointment_group
        if hasattr(group, "offer_lines"):
            return [b for b in group.offer_lines if b.status != Booking.Status.CANCELLED]
        return list(group.bookings.exclude(status=Booking.Status.CANCELLED).select_related(
            "service", "variant", "order_item"
        ))

    def _service_image_url(self, service):
        image = service.image
        if not image:
            return None
        try:
            url = image.url
        except (ValueError, OSError):
            return None
        request = self.context.get("request")
        return request.build_absolute_uri(url) if request else url

    def get_service_image_url(self, obj):
        return self._service_image_url(obj.booking.service)

    def _accepted_worker_access(self, obj):
        from apps.bookings.models import Booking
        from apps.workers.models import WorkerProfile
        return bool(
            obj.status == obj.Status.ACCEPTED
            and obj.accepted_at
            and obj.worker.status == WorkerProfile.Status.APPROVED
            and obj.booking.status in (Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS)
        )

    def _distance(self, obj):
        from math import isfinite
        from apps.core.coverage import distance_meters
        if obj.status != obj.Status.PENDING or not obj.booking.address_id:
            return None
        address = obj.booking.address
        distance = distance_meters(
            obj.worker.latitude, obj.worker.longitude, address.latitude, address.longitude,
        )
        return distance if isfinite(distance) else None

    def get_base_distance_km(self, obj):
        # Keep the integer upper bound for installed older clients.
        from math import ceil
        metres = self._distance(obj)
        return max(1, ceil(metres / 1000)) if metres is not None else None

    def get_distance_meters(self, obj):
        metres = self._distance(obj)
        return round(metres) if metres is not None else None

    def get_eligible_reward_jobs(self, obj):
        # Preview progress only. The completion flow still owns the actual award.
        from apps.workers.missions import reward_preview
        if obj.status != obj.Status.PENDING:
            return 0
        if obj.appointment_group_id:
            rows = self._active_group(obj)
        elif obj.order_id:
            rows = (item.booking for item in obj.order.items.all())
        else:
            rows = [obj.booking]
        return sum(reward_preview(row) for row in rows)

    def get_service_address(self, obj):
        return obj.booking.address.full_address if self._accepted_worker_access(obj) else None

    def get_address_latitude(self, obj):
        if not self._accepted_worker_access(obj):
            return None
        return obj.booking.address.latitude

    def get_address_longitude(self, obj):
        if not self._accepted_worker_access(obj):
            return None
        return obj.booking.address.longitude


    def get_customer_issue_photo_url(self, obj):
        answers = obj.booking.customer_answers or {}
        if not answers.get("_airway_issue_photo"):
            return None
        request = self.context.get("request")
        path = f"/api/v1/bookings/issue-photos/{obj.booking_id}/"
        return request.build_absolute_uri(path) if request else path

    def get_order_id(self, obj):
        if obj.order_id:
            return obj.order_id
        order_item = getattr(obj.booking, "order_item", None)
        return order_item.order_id if order_item else None

    def _customer_contact_available(self, obj):
        from datetime import timedelta
        from django.utils import timezone
        from apps.workers.models import WorkerProfile
        return bool(
            obj.status == obj.Status.ACCEPTED
            and obj.accepted_at
            and obj.worker.status == WorkerProfile.Status.APPROVED
            and obj.booking.status in (Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS)
            and obj.booking.scheduled_at
            and timezone.now() >= obj.booking.scheduled_at - timedelta(hours=1)
        )

    def get_booking_notes(self, obj):
        value = obj.booking.notes or ""
        return value if self._customer_contact_available(obj) else mask_personal_contact_details(value)

    def get_appointment_group_message(self, obj):
        value = obj.appointment_group.customer_message if obj.appointment_group_id else ""
        return value if self._customer_contact_available(obj) else mask_personal_contact_details(value)

    def get_form_responses(self, obj):
        rows = BookingFormResponseSerializer(
            obj.booking.form_responses.all(), many=True, context=self.context
        ).data
        return rows if self._customer_contact_available(obj) else mask_personal_contact_details(rows)

    def get_appointment_group_services(self, obj):
        if not obj.appointment_group_id:
            return []
        return self.get_order_services(obj)

    def get_worker_payout(self, obj):
        """Mirror the settled worker-earning calculation for a pre-acceptance estimate."""
        from decimal import Decimal, ROUND_HALF_UP
        if obj.status == obj.Status.ACCEPTED:
            from apps.workers.models import WorkerEarning
            locked = WorkerEarning.objects.filter(
                worker=obj.worker, extra_work__isnull=True
            )
            if obj.appointment_group_id:
                locked = locked.filter(booking__appointment_group_id=obj.appointment_group_id)
            elif obj.order_id:
                locked = locked.filter(booking__order_item__order_id=obj.order_id)
            else:
                locked = locked.filter(booking_id=obj.booking_id)
            from apps.workers.earnings import settled_components
            locked_rows = list(
                locked.exclude(booking__status=Booking.Status.CANCELLED)
                .exclude(net_amount__isnull=True)
                .prefetch_related("cod_allocations", "cod_remittance_offsets", "recovery_offsets")
            )
            if locked_rows:
                # Match the job screen even when part of the pay was kept in cash.
                locked_total = sum(
                    (row.net_amount + sum(settled_components(row)) for row in locked_rows),
                    Decimal("0.00"),
                )
                return str(locked_total) if locked_total > 0 else None
        fixed_models = ("fixed_service_payout_v1", "admin_approved_quote_payout_v1")
        if obj.appointment_group_id:
            payout_rows = [
                row.worker_payout_snapshot or {}
                for row in self._active_group(obj)
            ]
        elif obj.order_id:
            # Parent-order offers cover all active service lines. Aggregate their
            # immutable payout snapshots just like appointment-group offers.
            payout_rows = [
                item.booking.worker_payout_snapshot or {}
                for item in obj.order.items.exclude(
                    booking__status=Booking.Status.CANCELLED
                ).select_related("booking")
            ]
        else:
            payout_rows = [obj.booking.worker_payout_snapshot or {}]

        if payout_rows and all(
            row.get("pricing_model") in fixed_models
            and row.get("total") not in (None, "")
            for row in payout_rows
        ):
            return str(sum(
                (Decimal(str(row["total"])) for row in payout_rows),
                Decimal("0.00"),
            ))
        if any(row.get("pricing_model") in fixed_models for row in payout_rows):
            # Never silently replace a partially configured fixed payout with
            # the legacy commission calculation.
            return None

        rate = obj.worker.commission_rate
        if rate is None:
            return None
        if obj.appointment_group_id:
            rows = self._active_group(obj)
            gross = sum(
                (Decimal(str(item.order_item.line_subtotal or "0.00"))
                 for item in rows if hasattr(item, "order_item")),
                Decimal("0.00"),
            )
        elif obj.order_id:
            gross = sum(
                (Decimal(str(item.line_subtotal or "0.00"))
                 for item in obj.order.items.exclude(booking__status=Booking.Status.CANCELLED)),
                Decimal("0.00"),
            )
        else:
            order_item = getattr(obj.booking, "order_item", None)
            if order_item:
                gross = Decimal(str(order_item.line_subtotal or "0.00"))
            else:
                snapshot = obj.booking.pricing_snapshot or {}
                gross = Decimal(str(snapshot.get("subtotal", snapshot.get("total", "0.00"))))
        if gross <= 0:
            return None
        commission = (gross * rate / Decimal("100")).quantize(
            Decimal("0.01"), rounding=ROUND_HALF_UP
        )
        net_amount = gross - commission
        return str(net_amount) if net_amount > 0 else None

    def get_order_services(self, obj):
        if obj.appointment_group_id:
            return [{
                "booking_id": item.id,
                "service_id": item.service_id,
                "service_title": item.service.title,
                "service_description": item.service.description,
                "material_requirements": item.service.material_requirements or [],
                "service_image_url": self._service_image_url(item.service),
                "service_unit_label": item.service.unit_label,
                "variant_title": item.variant.title if item.variant_id else None,
                "scheduled_at": item.scheduled_at,
                "quantity": item.order_item.quantity if hasattr(item, "order_item") else 1,
            } for item in self._active_group(obj)]
        if not obj.order_id:
            return [{
                "booking_id": obj.booking_id,
                "service_id": obj.booking.service_id,
                "service_title": obj.booking.service.title,
                "service_description": obj.booking.service.description,
                "material_requirements": obj.booking.service.material_requirements or [],
                "service_image_url": self._service_image_url(obj.booking.service),
                "service_unit_label": obj.booking.service.unit_label,
                "variant_title": obj.booking.variant.title if obj.booking.variant_id else None,
                "scheduled_at": obj.booking.scheduled_at,
            }]
        return [{
            "booking_id": item.booking_id,
            "service_id": item.booking.service_id,
            "service_title": item.booking.service.title,
            "service_description": item.booking.service.description,
            "material_requirements": item.booking.service.material_requirements or [],
            "service_image_url": self._service_image_url(item.booking.service),
            "service_unit_label": item.booking.service.unit_label,
            "variant_title": item.booking.variant.title if item.booking.variant_id else None,
            "scheduled_at": item.booking.scheduled_at,
            "quantity": item.quantity,
        } for item in obj.order.items.exclude(booking__status=Booking.Status.CANCELLED).select_related("booking__service", "booking__variant")]

    def get_expected_duration_minutes(self, obj):
        booking = obj.booking
        duration = (
            booking.variant.duration_minutes
            if booking.variant_id and booking.variant.duration_minutes
            else booking.service.duration_minutes
        ) or 60
        multiplier = 1 if booking.service.pricing_type == "per_unit" else max(self.get_quantity(obj), 1)
        return duration * multiplier

    def get_customer_answers(self, obj):
        answers = dict(obj.booking.customer_answers or {})
        answers.pop("_airway_issue_photo", None)
        if obj.booking.service.requires_female_worker:
            answers["professional_preference"] = "female"
        return answers if self._customer_contact_available(obj) else mask_personal_contact_details(answers)

    def get_professional_preference(self, obj):
        if obj.booking.service.requires_female_worker:
            return "female"
        return (obj.booking.customer_answers or {}).get("professional_preference", "any")

    def get_quantity(self, obj):
        order_item = getattr(obj.booking, "order_item", None)
        return order_item.quantity if order_item else int((obj.booking.pricing_snapshot or {}).get("quantity", 1))

    def get_service_title(self, obj):
        if obj.appointment_group_id:
            first_active = min(self._active_group(obj), key=lambda b: b.pk, default=None)
            if first_active:
                return first_active.service.title
        return obj.booking.service.title

    def get_can_accept(self, obj):
        return obj.worker.is_online and self._open_offer(obj)

    def get_requires_online(self, obj):
        return not obj.worker.is_online and self._open_offer(obj)

    def _open_offer(self, obj):
        from django.utils import timezone
        from apps.core.coverage import worker_in_range
        if obj.status != obj.Status.PENDING or not worker_in_range(obj.worker, obj.booking.address):
            return False
        if obj.appointment_group_id:
            active_statuses = [b.status for b in self._active_group(obj)]
            booking_eligible = bool(active_statuses) and all(
                value in ("pending", "confirmed") for value in active_statuses
            )
        else:
            booking_eligible = obj.booking.status in ("pending", "confirmed")
        return (
            obj.status == obj.Status.PENDING
            and booking_eligible
            and obj.worker.status == "approved"
            and obj.response_deadline is not None
            and obj.response_deadline > timezone.now()
            and self.get_worker_payout(obj) is not None
        )

    def get_can_decline(self, obj):
        return obj.status == obj.Status.PENDING

    def get_can_withdraw(self, obj):
        return obj.status in (obj.Status.PENDING, obj.Status.ACCEPTED)


from decimal import Decimal
from .models import CustomerCart, CartItem


class CartItemSerializer(serializers.ModelSerializer):
    service_title = serializers.CharField(source="service.title", read_only=True)
    variant_title = serializers.CharField(source="variant.title", read_only=True)
    booking_mode = serializers.CharField(source="service.booking_mode", read_only=True)
    service_unit_label = serializers.CharField(source="service.unit_label", read_only=True)
    has_issue_photo = serializers.SerializerMethodField()
    has_form_photos = serializers.SerializerMethodField()
    form_photo_keys = serializers.SerializerMethodField()
    line_total = serializers.SerializerMethodField()
    notes = serializers.CharField(required=False, allow_blank=True, max_length=1000)

    def get_has_issue_photo(self, obj):
        return bool((obj.category_answers or {}).get("_airway_issue_photo"))

    def get_has_form_photos(self, obj):
        photo_map = (obj.category_answers or {}).get("_airway_form_photos", {})
        return bool(photo_map) if isinstance(photo_map, dict) else False

    def get_form_photo_keys(self, obj):
        photo_map = (obj.category_answers or {}).get("_airway_form_photos", {})
        return list(photo_map.keys()) if isinstance(photo_map, dict) else []

    class Meta:
        model = CartItem
        fields = [
            "id", "service", "service_title", "variant", "variant_title", "booking_mode",
            "service_unit_label", "quantity", "addon_selections", "form_answers", "category_answers", "has_issue_photo", "has_form_photos", "form_photo_keys", "notes",
            "pricing_snapshot", "line_total", "schedule_data",
        ]
        read_only_fields = ["id", "service_title", "variant_title", "pricing_snapshot", "line_total"]

    def to_representation(self, instance):
        data = super().to_representation(instance)
        category_answers = data.get("category_answers")
        if isinstance(category_answers, dict):
            category_answers.pop("_airway_issue_photo", None)
            category_answers.pop("_airway_form_photos", None)
        return data

    def get_line_total(self, obj):
        return str(obj.line_total)

    def validate(self, attrs):
        instance = self.instance
        service = attrs.get("service", instance.service if instance else None)
        variant = attrs.get("variant", instance.variant if instance else None)
        quantity = attrs.get("quantity", instance.quantity if instance else 1)
        addons = attrs.get("addon_selections", instance.addon_selections if instance else [])
        answers = attrs.get("form_answers", instance.form_answers if instance else {})
        category_answers = attrs.get("category_answers", instance.category_answers if instance else {})
        if "category_answers" in attrs:
            if {"_airway_issue_photo", "_airway_form_photos"}.intersection(attrs["category_answers"]):
                raise serializers.ValidationError({
                    "category_answers": "Private photo metadata is managed by AIRway and cannot be supplied directly."
                })
            if instance:
                existing_private = {
                    key: value for key, value in (instance.category_answers or {}).items()
                    if key in {"_airway_issue_photo", "_airway_form_photos"}
                }
                category_answers = {**attrs["category_answers"], **existing_private}
                attrs["category_answers"] = category_answers
        existing_photo_map = {}
        if instance:
            raw_photo_map = (instance.category_answers or {}).get("_airway_form_photos", {})
            if isinstance(raw_photo_map, dict):
                existing_photo_map = dict(raw_photo_map)

        try:
            validate_beauty_audience(service, category_answers)
            required_worker_gender_for_booking(service, category_answers)
            from .repeat_preferences import validate_repeat_preference
            request = self.context.get("request")
            if request:
                validate_repeat_preference(request.user, service, category_answers)
        except ValueError as exc:
            raise serializers.ValidationError({"category_answers": str(exc)})

        quantity_limit = 10000 if service.pricing_type == Service.PricingType.PER_UNIT else 20
        if quantity < 1 or quantity > quantity_limit:
            label = service.unit_label or "units"
            raise serializers.ValidationError({
                "quantity": f"Quantity must be between 1 and {quantity_limit} {label}."
            })
        if not service.is_active:
            raise serializers.ValidationError({"service": "This service is not available."})
        if not service_booking_ready(service, variant):
            raise serializers.ValidationError({
                "service": "This service is not ready for the cart yet. AIRway is confirming its price."
            })
        if service.pricing_type == Service.PricingType.FIXED and (
            variant is None or variant.price <= 0
        ):
            raise serializers.ValidationError({"variant": "Choose a package with a confirmed price."})
        if not isinstance(addons, list) or not isinstance(answers, dict) or not isinstance(category_answers, dict):
            raise serializers.ValidationError("Add-ons must be a list and answers must be objects.")
        if variant and (variant.service_id != service.id or not variant.is_active):
            raise serializers.ValidationError({"variant": "Choose an active package for this service."})
        if variant and any(
            category_answers.get(key) != value
            for key, value in (variant.attributes or {}).items()
        ):
            raise serializers.ValidationError({"variant": "This package does not match the selected service details."})

        addon_ids = []
        for row in addons:
            if not isinstance(row, dict) or "id" not in row:
                raise serializers.ValidationError({"addon_selections": "Each add-on needs an id."})
            addon_ids.append(row["id"])
        if len(addon_ids) != len(set(addon_ids)):
            raise serializers.ValidationError({"addon_selections": "Duplicate add-ons are not allowed."})
        addon_map = {
            obj.id: obj for obj in AddOn.objects.filter(
                service=service, is_active=True, id__in=addon_ids
            )
        }
        if set(addon_ids) != set(addon_map):
            raise serializers.ValidationError({"addon_selections": "An add-on does not belong to this service."})

        service_fields = list(service.form_fields.filter(is_active=True))
        field_map = {obj.key: obj for obj in service_fields}
        if set(answers) - set(field_map):
            raise serializers.ValidationError({"form_answers": "An unknown question was supplied."})
        try:
            visible_fields = visible_form_fields(
                service_fields, category_answers=category_answers, form_answers=answers
            )
        except ValueError:
            raise serializers.ValidationError({
                "form_answers": "This service has an invalid question configuration. Please contact support."
            })
        visible_keys = {field.key for field in visible_fields}
        for hidden_photo_key in set(existing_photo_map) - visible_keys:
            answers.pop(hidden_photo_key, None)
        if set(answers) - visible_keys:
            raise serializers.ValidationError({
                "form_answers": "An answer was supplied for a question that is not applicable."
            })
        if existing_photo_map:
            retained_photo_map = {
                key: value for key, value in existing_photo_map.items()
                if key in visible_keys
            }
            for photo_key in retained_photo_map:
                answers.setdefault(photo_key, "uploaded")
            if retained_photo_map:
                category_answers["_airway_form_photos"] = retained_photo_map
            else:
                category_answers.pop("_airway_form_photos", None)
            attrs["category_answers"] = category_answers
            attrs["form_answers"] = answers
        for field in visible_fields:
            value = answers.get(field.key)
            if (
                field.is_required
                and value in (None, "")
                and not self.context.get("allow_incomplete", False)
            ):
                raise serializers.ValidationError({"form_answers": f"{field.label} is required."})
            if field.field_type == "photo":
                photo_map = category_answers.get("_airway_form_photos", {})
                has_photo = isinstance(photo_map, dict) and bool(photo_map.get(field.key))
                if value == "uploaded" and not has_photo:
                    raise serializers.ValidationError({
                        "form_answers": f"Upload the photo for {field.label} again."
                    })
                if field.is_required and not has_photo and not self.context.get("allow_incomplete", False):
                    raise serializers.ValidationError({
                        "form_answers": f"Upload a photo for {field.label}."
                    })
                continue
            if value in (None, ""):
                continue

            # Choice answers must match the live catalogue options. Accept both
            # legacy string options and structured {label, value} options.
            if field.field_type == "date" and not _is_valid_iso_date(value):
                raise serializers.ValidationError({
                    "form_answers": f"Enter a valid date (YYYY-MM-DD) for {field.label}."
                })

            if field.field_type in ("select", "choice"):
                allowed_values = set()
                for option in (field.options or []):
                    if isinstance(option, dict):
                        option_value = option.get("value", option.get("label"))
                    else:
                        option_value = option
                    if option_value is not None:
                        allowed_values.add(str(option_value))
                if str(value) not in allowed_values:
                    raise serializers.ValidationError({
                        "form_answers": f"Choose a valid option for {field.label}."
                    })

            if field.field_type == "number":
                try:
                    Decimal(str(value))
                except (ArithmeticError, TypeError, ValueError):
                    raise serializers.ValidationError({
                        "form_answers": f"Enter a valid number for {field.label}."
                    })

        if variant:
            base = Decimal(variant.price)
            base_title = variant.title
        elif service.variants.filter(is_active=True).exists():
            raise serializers.ValidationError({"variant": "Please select a package."})
        else:
            base = Decimal("0")
            base_title = service.title

        addon_rows = []
        addon_total = Decimal("0")
        for row in addons:
            addon = addon_map[row["id"]]
            count = int(row.get("quantity", 1))
            if count < 1 or count > 20:
                raise serializers.ValidationError({"addon_selections": "Add-on quantity must be 1–20."})
            total = Decimal(addon.price) * count
            addon_total += total
            addon_rows.append({
                "id": addon.id, "title": addon.title,
                "unit_price": str(addon.price), "quantity": count, "total": str(total),
            })

        visit_fee = Decimal(service.visit_fee) if service.booking_mode == "inspection" else Decimal("0")
        # Package and selected add-ons apply to each requested service unit.
        # The inspection/visit fee is a one-time charge for the cart line and
        # must never be multiplied by rooms, items or measured units.
        base_subtotal = base * quantity
        addons_subtotal = addon_total * quantity
        line_total = base_subtotal + addons_subtotal + visit_fee
        attrs["_cart_snapshot"] = {
            "base_title": base_title,
            "base_price": str(base),
            "quantity": quantity,
            "base_subtotal": str(base_subtotal),
            "visit_fee": str(visit_fee),
            "addons": addon_rows,
            "addons_total": str(addon_total),
            "addons_subtotal": str(addons_subtotal),
            "line_total": str(line_total),
        }
        return attrs

    def create(self, validated_data):
        snapshot = validated_data.pop("_cart_snapshot")
        return CartItem.objects.create(pricing_snapshot=snapshot, **validated_data)

    def update(self, instance, validated_data):
        snapshot = validated_data.pop("_cart_snapshot")
        if "category_answers" in validated_data:
            answers = dict(validated_data["category_answers"] or {})
            existing_photo = (instance.category_answers or {}).get("_airway_issue_photo")
            if existing_photo:
                answers["_airway_issue_photo"] = existing_photo
            validated_data["category_answers"] = answers
        schedule_affecting_fields = {
            "service", "variant", "quantity", "addon_selections",
            "form_answers", "category_answers", "notes",
        }
        if schedule_affecting_fields.intersection(validated_data):
            instance.schedule_data = {}
        for key, value in validated_data.items():
            setattr(instance, key, value)
        instance.pricing_snapshot = snapshot
        instance.save()
        return instance


class CustomerCartSerializer(serializers.ModelSerializer):
    items = CartItemSerializer(many=True, read_only=True)
    subtotal = serializers.SerializerMethodField()
    item_count = serializers.SerializerMethodField()
    campaign_preview = serializers.SerializerMethodField()

    class Meta:
        model = CustomerCart
        fields = ["id", "address", "schedule_mode", "items", "item_count", "subtotal", "campaign_preview", "updated_at"]
        read_only_fields = fields

    def get_subtotal(self, obj):
        return str(obj.subtotal)

    def get_item_count(self, obj):
        return sum(item.quantity for item in obj.items.all())

    def get_campaign_preview(self, obj):
        from apps.bookings.campaigns import build_customer_cart_campaign_preview
        return build_customer_cart_campaign_preview(cart=obj)

