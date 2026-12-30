from django.test import TestCase, TransactionTestCase, override_settings
from decimal import Decimal
from django.utils import timezone
from rest_framework.test import APIClient
from django.db import IntegrityError, transaction, connection, close_old_connections
from datetime import timedelta, time, datetime
from unittest.mock import patch
from unittest import skipUnless
import threading
import pytz
import re
import datetime as dt_module

from apps.accounts.models import User, Address
from apps.catalog.models import Category, Service, ServiceVariant, AddOn, FormField, CityService
from apps.core.models import City, Zone
from apps.workers.models import (
    WorkerProfile,
    WorkerService,
    WorkerZone,
    WorkerSchedule,
    WorkerLeave,
)
from apps.bookings.models import Booking, WorkerOffer, BookingAssignment, BookingCompletionOTP, CustomerCart, CartItem, Order, OrderItem, RecurringWashPlan, RecurringWashVisit
from django.contrib.auth.hashers import make_password
from apps.availability.models import WorkerBlockedSlot
from apps.notifications.models import Notification
from apps.bookings.serializers import CartItemSerializer
from apps.bookings.services import SlotConflictError


from apps.bookings.testing import cover_services, visit_at_eleven


class BookingAPITestMixin:
    provide_coverage = False
    """Mixin to set up common test data for booking tests."""

    def _create_user(self, phone="+919876543210"):
        return User.objects.create_user(phone=phone, password="password123")

    def _start_job_with_arrival_otp(self, worker_client, booking_id, customer):
        assignment = BookingAssignment.objects.get(booking_id=booking_id)
        arrived = worker_client.post(
            f"/api/v1/workers/jobs/{assignment.pk}/arrived/",
            {},
            format="json",
        )
        if arrived.status_code != 200:
            return arrived
        customer_client = APIClient()
        customer_client.force_authenticate(user=customer)
        issued = customer_client.post(
            f"/api/v1/bookings/{booking_id}/service-start-otp/",
            {},
            format="json",
        )
        self.assertEqual(issued.status_code, 200, issued.data)
        code = issued.data["code"]
        return worker_client.post(
            f"/api/v1/bookings/{booking_id}/start/",
            {"start_otp": code},
            format="json",
        )

    def _create_category(self, title="Cleaning", slug="cleaning"):
        return Category.objects.create(title=title, slug="cleaning")

    def _create_service(self, category, title="Home Cleaning"):
        service = Service.objects.create(
            category=category,
            title=title,
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        # Support both fixture creation orders: service-before-address and
        # address-before-service.
        for city in City.objects.all():
            CityService.objects.get_or_create(
                city=city,
                service=service,
                defaults={"is_active": True},
            )
        if self.provide_coverage:
            cover_services(service)
        return service

    def _create_variant(self, service, title="Premium", price=500, mrp=600, duration_minutes=60):
        return ServiceVariant.objects.create(
            service=service,
            title=title,
            price=price,
            mrp=mrp,
            duration_minutes=duration_minutes,
            worker_payout=(Decimal(str(price)) * Decimal("0.60")).quantize(Decimal("0.01")),
        )

    def _create_address(self, user, label="home"):
        # Create zone hierarchy
        city, _ = City.objects.get_or_create(name="Mumbai", defaults={"state": "Maharashtra", "booking_enabled": True})
        zone, _ = Zone.objects.get_or_create(name="Dadar", defaults={"city": city, "is_active": True})
        # Booking API tests use a dedicated Mumbai fixture area. Give that test
        # zone an explicit polygon so production Rawatbhata coverage checks stay
        # enabled instead of bypassing geographic validation in test settings.
        zone.coverage_polygon = {
            "type": "Polygon",
            "coordinates": [[
                [72.80, 19.00], [72.95, 19.00], [72.95, 19.20],
                [72.80, 19.20], [72.80, 19.00],
            ]],
        }
        zone.save(update_fields=["coverage_polygon", "updated_at"])

        address = Address.objects.create(
            user=user,
            label=label,
            house_details="Floor 2, Apt 301",
            landmark="Near XYZ Mall",
            full_address="123 Main Street, Near XYZ Mall, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=zone,
        )

        # Make fixture services available in the address city, as required
        # by the production serviceability validation.
        for service in Service.objects.filter(is_active=True):
            CityService.objects.get_or_create(
                city=city,
                service=service,
                defaults={"is_active": True},
            )
        return address

    def _mark_advance_paid_and_dispatch(self, booking):
        """Create a deterministic verified-advance fixture for dispatch tests."""
        from decimal import Decimal, ROUND_HALF_UP
        from apps.bookings.models import OrderItem
        from apps.payments.models import Payment
        from apps.bookings.dispatcher import DispatcherService

        booking.refresh_from_db()
        order_item = OrderItem.objects.filter(booking=booking).select_related("order").first()
        if order_item:
            order = order_item.order
            items = list(order.items.all())
            advance_total = (Decimal(str(order.total_amount)) * Decimal("0.30")).quantize(
                Decimal("0.01"), rounding=ROUND_HALF_UP
            )
            balance_total = Decimal(str(order.total_amount)) - advance_total
            advance_rows, balance_rows = [], []
            allocated_advance = Decimal("0.00")
            allocated_balance = Decimal("0.00")
            for index, item in enumerate(items):
                if index == len(items) - 1:
                    advance_line = advance_total - allocated_advance
                    balance_line = balance_total - allocated_balance
                else:
                    advance_line = (advance_total * item.line_total / order.total_amount).quantize(
                        Decimal("0.01"), rounding=ROUND_HALF_UP
                    )
                    balance_line = item.line_total - advance_line
                    allocated_advance += advance_line
                    allocated_balance += balance_line
                advance_rows.append({
                    "order_item_id": item.pk, "booking_id": item.booking_id,
                    "amount": str(advance_line),
                })
                balance_rows.append({
                    "order_item_id": item.pk, "booking_id": item.booking_id,
                    "amount": str(balance_line),
                })
            order.metadata = {
                **(order.metadata or {}),
                "payment_allocation_v1": {
                    "percentage": "30", "advance_total": str(advance_total),
                    "balance_total": str(balance_total),
                    "advance": advance_rows, "balance": balance_rows,
                },
            }
            order.save(update_fields=["metadata", "updated_at"])
            Payment.objects.create(
                order=order, customer=order.customer, stage=Payment.Stage.ADVANCE,
                amount=advance_total, status=Payment.Status.PAID,
                method=Payment.Method.RAZORPAY, razorpay_payment_id="test_captured_advance",
                paid_at=timezone.now(),
            )
            return DispatcherService.dispatch_order(order)

        total = Decimal(str((booking.pricing_snapshot or {}).get("total", booking.total_amount)))
        advance = (total * Decimal("0.30")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        Payment.objects.create(
            booking=booking, customer=booking.customer, stage=Payment.Stage.ADVANCE,
            amount=advance, status=Payment.Status.PAID,
            method=Payment.Method.RAZORPAY, razorpay_payment_id="test_captured_advance",
            paid_at=timezone.now(),
        )
        return DispatcherService.dispatch_offers(booking)


class BookingCreateTest(BookingAPITestMixin, TestCase):
    """Test booking creation endpoint."""

    provide_coverage = True

    def setUp(self):
        self.client = APIClient()
        self.user = self._create_user()
        self.client.force_authenticate(user=self.user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service)
        self.address = self._create_address(self.user)

    def test_booking_api_rejects_service_outside_selected_beauty_audience(self):
        beauty = Category.objects.create(title="Beauty", slug="beauty")
        hair = Category.objects.create(
            title="Hair Services", slug="hair-services", parent=beauty
        )
        service = self._create_service(hair, title="Men's Haircut")
        service.audience = "men"
        service.save(update_fields=["audience"])
        variant = self._create_variant(service)

        response = self.client.post("/api/v1/bookings/", {
            "service": service.id,
            "variant": variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(2)).isoformat(),
            "address_id": self.address.id,
            "category_answers": {"beauty_audience": "women"},
        }, format="json")

        self.assertEqual(response.status_code, 400)
        self.assertIn("not listed for the selected Beauty audience", str(response.data))

    def test_dispatcher_only_returns_female_workers_when_preferred(self):
        beauty = Category.objects.create(title="Beauty", slug="beauty-root")
        service = self._create_service(beauty, title="Facial")
        zone = self.address.zone
        local_start = timezone.localtime(visit_at_eleven(2)).replace(
            hour=12, minute=0, second=0, microsecond=0
        )
        female_user = self._create_user("+919876543221")
        male_user = self._create_user("+919876543222")
        female = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=female_user, status=WorkerProfile.Status.APPROVED,
            gender=WorkerProfile.Gender.FEMALE, is_online=True,
        )
        male = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=male_user, status=WorkerProfile.Status.APPROVED,
            gender=WorkerProfile.Gender.MALE, is_online=True,
        )
        for worker in (female, male):
            WorkerService.objects.create(worker=worker, service=service)
            WorkerZone.objects.create(worker=worker, zone=zone)
            WorkerSchedule.objects.create(
                worker=worker,
                weekday=local_start.weekday(),
                start_time=time(0, 0),
                end_time=time(23, 59),
                is_active=True,
            )

        from apps.bookings.dispatcher import DispatcherService
        eligible = DispatcherService._get_eligible_workers(
            service=service,
            address=self.address,
            scheduled_at=local_start,
            duration_minutes=60,
            exclude_customer_id=self.user.id,
            required_gender=WorkerProfile.Gender.FEMALE,
        )
        self.assertEqual(list(eligible.values_list("id", flat=True)), [female.id])

        variant = self._create_variant(service)
        response = self.client.post("/api/v1/bookings/", {
            "service": service.id,
            "variant": variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": local_start.isoformat(),
            "address_id": self.address.id,
            "category_answers": {"professional_preference": "female"},
        }, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        booking = Booking.objects.get(pk=response.data["id"])
        self._mark_advance_paid_and_dispatch(booking)
        offers = list(WorkerOffer.objects.filter(booking=booking))
        self.assertEqual([offer.worker_id for offer in offers], [female.id])
        from apps.bookings.serializers import WorkerOfferSerializer
        offer_data = WorkerOfferSerializer(offers[0]).data
        self.assertEqual(offer_data["professional_preference"], "female")
        self.assertEqual(
            offer_data["customer_answers"]["professional_preference"], "female"
        )

    def test_beauty_booking_rejects_preference_when_no_female_worker_is_available(self):
        beauty = Category.objects.create(title="Beauty", slug="beauty-root")
        service = self._create_service(beauty, title="Facial")
        variant = self._create_variant(service)
        response = self.client.post("/api/v1/bookings/", {
            "service": service.id,
            "variant": variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "category_answers": {"professional_preference": "female"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("category_answers", response.data)
        self.assertIn("No female professional", str(response.data))

    def test_beauty_slot_availability_reports_female_worker_unavailable(self):
        beauty = Category.objects.create(title="Beauty", slug="beauty-root")
        service = self._create_service(beauty, title="Facial")
        variant = self._create_variant(service)
        response = self.client.post("/api/v1/bookings/check_availability/", {
            "service": service.id,
            "variant_id": variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "category_answers": {"professional_preference": "female"},
        }, format="json")
        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.data["available"])
        self.assertEqual(response.data["reason"], "female_professional_unavailable")

    def test_non_beauty_booking_rejects_female_professional_preference(self):
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "category_answers": {"professional_preference": "female"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("category_answers", response.data)

    def test_beauty_booking_defaults_to_no_professional_preference(self):
        beauty = Category.objects.create(title="Beauty", slug="beauty-root")
        service = self._create_service(beauty, title="Facial")
        variant = self._create_variant(service)
        response = self.client.post("/api/v1/bookings/", {
            "service": service.id,
            "variant": variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
        }, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(response.data["customer_answers"].get("professional_preference", "any"), "any")

    def test_create_booking_with_minimal_data(self):
        """Should create booking with required fields only."""
        future_time = visit_at_eleven(1)

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 201)
        self.assertIn("id", response.data)
        self.assertEqual(response.data["service"], self.service.id)
        self.assertEqual(response.data["status"], "pending")

    def test_create_booking_preserves_quantity_in_price_snapshot(self):
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "quantity": 2,
        }, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(response.data["pricing_snapshot"]["quantity"], 2)
        self.assertEqual(response.data["pricing_snapshot"]["subtotal"], "1000.00")
        self.assertEqual(response.data["pricing_snapshot"]["total"], "1180.00")

    def test_create_booking_with_addons(self):
        """Should create booking with add-ons and calculate pricing."""
        addon = AddOn.objects.create(
            service=self.service,
            title="Deep Clean",
            price=200,
            mrp=250,
        )
        future_time = visit_at_eleven(1)

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
            "addon_ids": [addon.id],
        }, format="json")

        self.assertEqual(response.status_code, 201)
        self.assertIn("addons", response.data)
        self.assertEqual(len(response.data["addons"]), 1)
        self.assertEqual(response.data["addons"][0]["addon_title"], "Deep Clean")

    def test_create_booking_with_form_responses(self):
        """Should create booking with form field responses."""
        form_field = FormField.objects.create(
            service=self.service,
            key="car_type",
            label="Car Type",
            field_type="select",
            options=["Sedan", "SUV", "Hatchback"],
            is_required=True,
        )

        future_time = visit_at_eleven(1)

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
            "form_responses": {"car_type": "SUV"},
        }, format="json")

        self.assertEqual(response.status_code, 201)
        self.assertIn("form_responses", response.data)

    def test_create_booking_rejects_omitted_required_form_answer(self):
        """A required active question cannot be bypassed by omitting its key."""
        FormField.objects.create(
            service=self.service,
            key="property_type",
            label="Property type",
            field_type="select",
            options=["Apartment", "Villa"],
            is_required=True,
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_create_booking_rejects_choice_outside_catalogue(self):
        """Choice answers must be one of the options configured for the service."""
        FormField.objects.create(
            service=self.service,
            key="car_type",
            label="Car Type",
            field_type="select",
            options=["Sedan", "SUV", "Hatchback"],
            is_required=True,
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"car_type": "Truck"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_create_booking_rejects_invalid_numeric_answer(self):
        """Numeric form fields must reject non-numeric values."""
        FormField.objects.create(
            service=self.service,
            key="room_count",
            label="Room count",
            field_type="number",
            is_required=True,
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"room_count": "many"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_create_booking_accepts_valid_iso_date_answer(self):
        FormField.objects.create(
            service=self.service, key="event_date", label="Event date",
            field_type="date", is_required=True,
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"event_date": "2026-12-20"},
        }, format="json")
        self.assertEqual(response.status_code, 201, response.data)
        self.assertEqual(response.data["form_responses"][0]["value"], "2026-12-20")

    def test_create_booking_rejects_invalid_iso_date_answer(self):
        FormField.objects.create(
            service=self.service, key="event_date", label="Event date",
            field_type="date", is_required=True,
        )
        for invalid_date in ("20-12-2026", "2026-02-30", "2026-2-03"):
            with self.subTest(invalid_date=invalid_date):
                response = self.client.post("/api/v1/bookings/", {
                    "service": self.service.id,
                    "variant": self.variant.id,
                    "booking_mode": "scheduled",
                    "scheduled_at": (visit_at_eleven(1)).isoformat(),
                    "address_id": self.address.id,
                    "form_responses": {"event_date": invalid_date},
                }, format="json")
                self.assertEqual(response.status_code, 400)
                self.assertIn("form_responses", response.data)

    def test_create_booking_requires_visible_conditional_date_answer(self):
        FormField.objects.create(
            service=self.service, key="occasion", label="Occasion",
            field_type="select", options=["Wedding", "Party"], is_required=True,
        )
        FormField.objects.create(
            service=self.service, key="event_date", label="Event date",
            field_type="date", is_required=True,
            visibility_rules=[{"field": "occasion", "operator": "equals", "value": "Wedding"}],
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"occasion": "Wedding"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_cart_rejects_invalid_date_answer(self):
        FormField.objects.create(
            service=self.service, key="event_date", label="Event date",
            field_type="date", is_required=True,
        )
        serializer = CartItemSerializer(data={
            "service": self.service.id,
            "variant": self.variant.id,
            "quantity": 1,
            "addon_selections": [],
            "form_answers": {"event_date": "2026-02-30"},
            "category_answers": {},
            "notes": "",
        })
        self.assertFalse(serializer.is_valid())
        self.assertIn("form_answers", serializer.errors)

    def test_create_booking_does_not_require_hidden_conditional_answer(self):
        FormField.objects.create(
            service=self.service, key="vehicle_type", label="Vehicle type",
            field_type="select", options=["Sedan", "SUV"], is_required=True,
        )
        FormField.objects.create(
            service=self.service, key="seat_count", label="Seat count",
            field_type="number", is_required=True,
            visibility_rules=[{
                "field": "vehicle_type", "operator": "equals", "value": "SUV",
            }],
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"vehicle_type": "Sedan"},
        }, format="json")
        self.assertEqual(response.status_code, 201, response.data)

    def test_create_booking_requires_visible_conditional_answer(self):
        FormField.objects.create(
            service=self.service, key="vehicle_type", label="Vehicle type",
            field_type="select", options=["Sedan", "SUV"], is_required=True,
        )
        FormField.objects.create(
            service=self.service, key="seat_count", label="Seat count",
            field_type="number", is_required=True,
            visibility_rules=[{
                "field": "vehicle_type", "operator": "equals", "value": "SUV",
            }],
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"vehicle_type": "SUV"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_create_booking_rejects_answer_for_hidden_conditional_question(self):
        FormField.objects.create(
            service=self.service, key="vehicle_type", label="Vehicle type",
            field_type="select", options=["Sedan", "SUV"], is_required=True,
        )
        FormField.objects.create(
            service=self.service, key="seat_count", label="Seat count",
            field_type="number", is_required=False,
            visibility_rules=[{
                "field": "vehicle_type", "operator": "equals", "value": "SUV",
            }],
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {"vehicle_type": "Sedan", "seat_count": "5"},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_create_booking_fails_closed_for_invalid_visibility_configuration(self):
        FormField.objects.create(
            service=self.service, key="special_detail", label="Special detail",
            field_type="text", is_required=True,
            visibility_rules=[{
                "field": "vehicle_type", "operator": "unsupported", "value": "SUV",
            }],
        )
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": (visit_at_eleven(1)).isoformat(),
            "address_id": self.address.id,
            "form_responses": {},
        }, format="json")
        self.assertEqual(response.status_code, 400)
        self.assertIn("form_responses", response.data)

    def test_create_booking_fails_with_past_date(self):
        """Should reject booking with past scheduled time."""
        past_time = timezone.now() - timezone.timedelta(hours=1)

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": past_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 400)
        self.assertIn("scheduled_at", response.data)

    def test_create_booking_fails_with_invalid_address(self):
        """Should reject booking with address not belonging to user."""
        other_user = self._create_user("+919876543211")
        other_address = self._create_address(other_user)
        future_time = visit_at_eleven(1)

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": other_address.id,
        }, format="json")

        self.assertEqual(response.status_code, 400)
        self.assertIn("address_id", response.data)

    def test_create_booking_fails_with_invalid_variant(self):
        """Should reject booking where variant belongs to different service."""
        other_service = self._create_service(Category.objects.create(title="Beauty", slug="beauty"))
        other_variant = self._create_variant(other_service, title="Manicure")
        future_time = visit_at_eleven(1)

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": other_variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 400)
        self.assertIn("variant", response.data)

    def test_create_booking_pickup_drop_requires_drop_time(self):
        """Should require drop_scheduled_at for pickup_drop mode."""
        # Create a service that supports pickup_drop mode
        pickup_drop_service = Service.objects.create(
            category=self.category,
            title="Pickup Drop Service",
            booking_mode=Service.BookingMode.PICKUP_DROP,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        pickup_drop_variant = ServiceVariant.objects.create(
            service=pickup_drop_service,
            title="Basic",
            price=300,
            mrp=400,
            worker_payout=180,
        )

        future_time = timezone.now() + timezone.timedelta(hours=1)

        response = self.client.post("/api/v1/bookings/", {
            "service": pickup_drop_service.id,
            "variant": pickup_drop_variant.id,
            "booking_mode": "pickup_drop",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 400)
        self.assertIn("drop_scheduled_at", response.data)


class BookingListTest(BookingAPITestMixin, TestCase):
    """Test booking list endpoint."""

    provide_coverage = True

    def setUp(self):
        self.client = APIClient()
        self.user = self._create_user()
        self.client.force_authenticate(user=self.user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service)
        self.address = self._create_address(self.user)

    def test_list_user_bookings(self):
        """Should return only authenticated user's bookings."""
        future_time = visit_at_eleven(1)

        self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        response = self.client.get("/api/v1/bookings/")
        self.assertEqual(response.status_code, 200)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(len(results), 1)

    def test_list_bookings_filter_by_status(self):
        """Should filter bookings by status."""
        future_time = visit_at_eleven(1)

        self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        response = self.client.get("/api/v1/bookings/?status=pending")
        self.assertEqual(response.status_code, 200)


class BookingCancelTest(BookingAPITestMixin, TestCase):
    """Test booking cancellation endpoint."""

    provide_coverage = True

    def setUp(self):
        self.client = APIClient()
        self.user = self._create_user()
        self.client.force_authenticate(user=self.user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service)
        self.address = self._create_address(self.user)
        self.future_time = visit_at_eleven(1)

    def test_booking_records_change_only_through_dedicated_actions(self):
        booking = Booking.objects.create(
            customer=self.user, address=self.address, service=self.service,
            scheduled_at=self.future_time, status=Booking.Status.PENDING,
        )
        url = f"/api/v1/bookings/{booking.pk}/"
        self.assertEqual(self.client.patch(url, {}, format="json").status_code, 405)
        self.assertEqual(self.client.put(url, {}, format="json").status_code, 405)
        self.assertEqual(self.client.delete(url).status_code, 405)
        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.PENDING)

    def test_cancel_pending_booking(self):
        """Should cancel a pending booking."""
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": self.future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]

        response = self.client.post(f"/api/v1/bookings/{booking_id}/cancel/", {
            "reason": "Customer requested cancellation"
        }, format="json")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["status"], "cancelled")

    def test_cancel_confirmed_booking_allowed(self):
        """Should allow cancelling confirmed bookings."""
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": self.future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        from apps.bookings.models import Booking
        booking = Booking.objects.get(id=create_resp.data["id"])
        booking.status = Booking.Status.CONFIRMED
        booking.save()

        response = self.client.post(f"/api/v1/bookings/{booking.id}/cancel/", {
            "reason": "Customer request"
        }, format="json")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["status"], "cancelled")

    def test_cannot_cancel_completed_booking(self):
        """Should not allow cancelling completed bookings."""
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": self.future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        from apps.bookings.models import Booking
        booking = Booking.objects.get(id=create_resp.data["id"])
        booking.status = Booking.Status.COMPLETED
        booking.save()

        response = self.client.post(f"/api/v1/bookings/{booking.id}/cancel/", {
            "reason": "Cannot cancel"
        }, format="json")

        self.assertEqual(response.status_code, 400)


    def test_customer_cannot_cancel_after_scheduled_start_time(self):
        from apps.bookings.models import Booking

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": self.future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")
        booking = Booking.objects.get(pk=create_resp.data["id"])
        booking.status = Booking.Status.CONFIRMED
        booking.scheduled_at = timezone.now() - timezone.timedelta(minutes=1)
        booking.save(update_fields=["status", "scheduled_at"])

        response = self.client.post(
            f"/api/v1/bookings/{booking.pk}/cancel/",
            {"reason": "Late cancellation attempt"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.CONFIRMED)


class BookingTrackTest(BookingAPITestMixin, TestCase):
    """Test booking tracking endpoint."""

    provide_coverage = True

    def setUp(self):
        self.client = APIClient()
        self.user = self._create_user()
        self.client.force_authenticate(user=self.user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service)
        self.address = self._create_address(self.user)

    def test_track_unassigned_booking(self):
        """Should indicate no worker assigned for unassigned booking."""
        future_time = visit_at_eleven(1)

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]

        response = self.client.get(f"/api/v1/bookings/{booking_id}/track/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["is_assigned"], False)


    def test_customer_worker_phone_unlocks_one_hour_before_current_accepted_slot(self):
        worker_user = self._create_user(phone="+919876543299")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        booking = Booking.objects.create(
            customer=self.user,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timedelta(hours=2),
            status=Booking.Status.ASSIGNED,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=worker,
        )

        response = self.client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertEqual(response.status_code, 200)
        self.assertIsNone(response.data["worker_phone"])
        self.assertFalse(response.data["worker_contact_available"])
        self.assertIsNone(response.data["worker_contact_available_at"])

        assignment.accepted_at = timezone.now()
        assignment.save(update_fields=["accepted_at"])
        response = self.client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertIsNone(response.data["worker_phone"])
        self.assertFalse(response.data["worker_contact_available"])
        self.assertIsNotNone(response.data["worker_contact_available_at"])

        # A customer reschedule must immediately move the contact unlock window.
        booking.scheduled_at = timezone.now() + timedelta(minutes=30)
        booking.save(update_fields=["scheduled_at", "updated_at"])
        response = self.client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertEqual(response.data["worker_phone"], worker_user.phone)
        self.assertTrue(response.data["worker_contact_available"])

        worker.status = WorkerProfile.Status.SUSPENDED
        worker.save(update_fields=["status", "updated_at"])
        response = self.client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertIsNone(response.data["worker_phone"])
        self.assertFalse(response.data["worker_contact_available"])
        self.assertIsNone(response.data["worker_contact_available_at"])


class BookingDetailTest(BookingAPITestMixin, TestCase):
    """Test booking detail endpoint."""

    provide_coverage = True

    def setUp(self):
        self.client = APIClient()
        self.user = self._create_user()
        self.client.force_authenticate(user=self.user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service)
        self.address = self._create_address(self.user)

    def test_booking_detail_includes_pricing_snapshot(self):
        """Should include pricing snapshot in detail response."""
        future_time = visit_at_eleven(1)

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        response = self.client.get(f"/api/v1/bookings/{booking_id}/")

        self.assertEqual(response.status_code, 200)
        self.assertIn("pricing_snapshot", response.data)
        self.assertIn("total", response.data["pricing_snapshot"])

    def test_booking_detail_includes_addons(self):
        """Should include addons in detail response."""
        addon = AddOn.objects.create(
            service=self.service,
            title="Deep Clean",
            price=200,
            mrp=250,
        )

        future_time = visit_at_eleven(1)

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
            "addon_ids": [addon.id],
        }, format="json")

        booking_id = create_resp.data["id"]
        response = self.client.get(f"/api/v1/bookings/{booking_id}/")

        self.assertEqual(response.status_code, 200)
        self.assertIn("addons", response.data)
        self.assertEqual(len(response.data["addons"]), 1)


class BookingAvailabilityTest(BookingAPITestMixin, TestCase):
    """Test slot availability checking."""

    def setUp(self):
        from apps.workers.models import WorkerProfile, WorkerService, WorkerZone, WorkerSchedule

        self.client = APIClient()
        self.user = self._create_user()
        self.client.force_authenticate(user=self.user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service, duration_minutes=60)
        self.address = self._create_address(self.user)

        # Create a worker for this service
        worker_user = User.objects.create_user(phone="+919876543220", password="password123", name="Test Worker")
        self.worker_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=4.5,
            acceptance_rate=95.0,
        )
        WorkerService.objects.create(worker=self.worker_profile, service=self.service)

        # Assign worker to address's zone
        zone = self.address.zone
        if zone:
            WorkerZone.objects.create(worker=self.worker_profile, zone=zone)

        # Create schedule for worker - all days (in local timezone Asia/Kolkata)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=self.worker_profile,
                weekday=day,
                start_time="09:00:00",
                end_time="21:00:00",
                is_active=True
            )

    def test_check_availability_slot_is_free(self):
        """Should return available=True for free slot."""
        # Use local timezone (Asia/Kolkata) for booking time to match worker schedule
        # Set booking at 14:00 (2 PM) on a future day to ensure it's within worker schedule (09:00-21:00)
        import pytz
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        # Book for tomorrow at 14:00 (ensures we're within 09:00-21:00 worker schedule)
        future_date = (now_local + timedelta(days=1)).date()
        future_time = local_tz.localize(datetime.combine(future_date, time(14, 0)))

        response = self.client.post("/api/v1/bookings/check_availability/", {
            "address_id": self.address.id,
            "service": self.service.id,
            "scheduled_at": future_time.isoformat(),
            "variant_id": self.variant.id,
            "booking_mode": "scheduled",
        }, format="json")

        self.assertEqual(response.status_code, 200)
        self.assertTrue(response.data["available"])

    def test_check_availability_slot_conflicts_with_existing(self):
        """Should return 409 Conflict for overlapping booking."""
        import pytz
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        # Book for tomorrow at 14:00 (within worker schedule 09:00-21:00)
        future_date = (now_local + timedelta(days=1)).date()
        future_time = local_tz.localize(datetime.combine(future_date, time(14, 0)))

        existing_booking_create = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        overlapping_time = future_time

        response = self.client.post("/api/v1/bookings/check_availability/", {
            "address_id": self.address.id,
            "service": self.service.id,
            "scheduled_at": overlapping_time.isoformat(),
            "variant_id": self.variant.id,
            "booking_mode": "scheduled",
        }, format="json")

        self.assertEqual(response.status_code, 409)
        self.assertFalse(response.data["available"])

    def test_check_availability_rejects_slot_without_an_eligible_worker(self):
        """A free service slot is not bookable when no worker covers its time."""
        import pytz
        local_tz = pytz.timezone("Asia/Kolkata")
        future_date = (timezone.now().astimezone(local_tz) + timedelta(days=2)).date()
        future_time = local_tz.localize(datetime.combine(future_date, time(14, 0)))
        WorkerSchedule.objects.filter(worker=self.worker_profile, weekday=future_date.weekday()).update(is_active=False)

        response = self.client.post("/api/v1/bookings/check_availability/", {
            "service": self.service.id,
            "scheduled_at": future_time.isoformat(),
            "variant_id": self.variant.id,
            "booking_mode": "scheduled",
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.data["available"])
        self.assertEqual(response.data["reason"], "no_eligible_professional")
        self.assertIn("No professional is currently available", response.data["message"])

    def test_check_availability_fails_with_past_datetime(self):
        """Should reject availability check with past datetime."""
        past_time = timezone.now() - timezone.timedelta(hours=1)

        response = self.client.post("/api/v1/bookings/check_availability/", {
            "address_id": self.address.id,
            "service": self.service.id,
            "scheduled_at": past_time.isoformat(),
            "variant_id": self.variant.id,
            "booking_mode": "scheduled",
        }, format="json")

        self.assertEqual(response.status_code, 400)

    def test_check_availability_pickup_drop_requires_drop_time(self):
        """Should fail for pickup_drop without drop_scheduled_at validation."""
        future_time = timezone.now() + timezone.timedelta(hours=1)

        response = self.client.post("/api/v1/bookings/check_availability/", {
            "address_id": self.address.id,
            "service": self.service.id,
            "scheduled_at": future_time.isoformat(),
            "variant_id": self.variant.id,
            "booking_mode": "pickup_drop",
            # No drop_scheduled_at - should fail validation
        }, format="json")

        # Should return 400 because drop time is required for pickup_drop
        self.assertEqual(response.status_code, 400)


    def test_earlier_non_overlapping_booking_does_not_block_slot(self):
        """A booking that ended before the requested slot must not block it."""
        from apps.bookings.services import check_slot_availability

        local_tz = pytz.timezone("Asia/Kolkata")
        tomorrow = (timezone.now().astimezone(local_tz) + timedelta(days=1)).date()
        earlier = local_tz.localize(datetime.combine(tomorrow, time(9, 0)))
        requested = local_tz.localize(datetime.combine(tomorrow, time(14, 0)))

        Booking.objects.create(
            customer=self.user,
            address=self.address,
            service=self.service,
            variant=self.variant,
            scheduled_at=earlier,
            status=Booking.Status.PENDING,
        )

        self.assertTrue(
            check_slot_availability(
                service=self.service,
                scheduled_at=requested,
                duration_minutes=60,
                booking_mode=Booking.BookingMode.SCHEDULED,
            )
        )

    def test_buffer_time_is_included_in_overlap_check(self):
        """A new slot inside the previous job's buffer must be rejected."""
        from apps.bookings.services import check_slot_availability, SlotConflictError

        local_tz = pytz.timezone("Asia/Kolkata")
        tomorrow = (timezone.now().astimezone(local_tz) + timedelta(days=1)).date()
        existing_start = local_tz.localize(datetime.combine(tomorrow, time(13, 0)))
        requested = local_tz.localize(datetime.combine(tomorrow, time(14, 15)))

        Booking.objects.create(
            customer=self.user,
            address=self.address,
            service=self.service,
            variant=self.variant,
            scheduled_at=existing_start,
            status=Booking.Status.PENDING,
        )

        with self.assertRaises(SlotConflictError):
            check_slot_availability(
                service=self.service,
                scheduled_at=requested,
                duration_minutes=60,
                booking_mode=Booking.BookingMode.SCHEDULED,
            )

    def test_back_to_back_slot_after_buffer_is_allowed(self):
        """A slot beginning exactly after duration plus buffer is available."""
        from apps.bookings.services import check_slot_availability

        local_tz = pytz.timezone("Asia/Kolkata")
        tomorrow = (timezone.now().astimezone(local_tz) + timedelta(days=1)).date()
        existing_start = local_tz.localize(datetime.combine(tomorrow, time(12, 0)))
        requested = local_tz.localize(datetime.combine(tomorrow, time(13, 30)))

        Booking.objects.create(
            customer=self.user,
            address=self.address,
            service=self.service,
            variant=self.variant,
            scheduled_at=existing_start,
            status=Booking.Status.PENDING,
        )

        self.assertTrue(
            check_slot_availability(
                service=self.service,
                scheduled_at=requested,
                duration_minutes=60,
                booking_mode=Booking.BookingMode.SCHEDULED,
            )
        )


class BookingDoubleBookingPreventionTest(BookingAPITestMixin, TestCase):
    """Test that double-booking is prevented at the database level."""

    def setUp(self):
        from apps.accounts.models import User
        from apps.workers.models import WorkerProfile, WorkerService, WorkerZone, WorkerSchedule
        from apps.core.models import Zone
        import pytz
        from datetime import timedelta

        self.client1 = APIClient()
        self.client2 = APIClient()

        self.user1 = self._create_user("+919876543210")
        self.user2 = self._create_user("+919876543211")

        self.client1.force_authenticate(user=self.user1)
        self.client2.force_authenticate(user=self.user2)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service, duration_minutes=60)
        self.address1 = self._create_address(self.user1)
        self.address2 = self._create_address(self.user2)

        # Create a worker for this service
        self.worker_user = User.objects.create_user(phone="+919876543212", password="password123", name="Test Worker")
        self.worker_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=4.5,
            acceptance_rate=95.0
        )
        # Assign worker to service
        WorkerService.objects.create(worker=self.worker_profile, service=self.service)
        # Assign worker to zone
        zone = self.address1.zone
        WorkerZone.objects.create(worker=self.worker_profile, zone=zone)
        # Create schedule for worker - all weekdays 09:00-21:00
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=self.worker_profile,
                weekday=day,
                start_time="09:00:00",
                end_time="21:00:00",
                is_active=True
            )

        # Store timezone for test methods
        self.local_tz = pytz.timezone('Asia/Kolkata')

    def test_double_booking_prevention_on_booking_creation(self):
        """Should prevent second user from booking the same slot."""
        from apps.bookings.models import Booking

        now_local = timezone.now().astimezone(self.local_tz)
        # Book for tomorrow at 14:00 (within worker schedule 09:00-21:00)
        future_date = (now_local + timedelta(days=1)).date()
        future_time = self.local_tz.localize(datetime.combine(future_date, time(14, 0)))

        # User 1 creates a booking
        response1 = self.client1.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address1.id,
        }, format="json")

        self.assertEqual(response1.status_code, 201)
        booking1_id = response1.data["id"]

        # Verify booking was created
        self.assertTrue(Booking.objects.filter(id=booking1_id).exists())

        # User 2 tries to create a booking for the same slot
        response2 = self.client2.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address2.id,
        }, format="json")

        # Should be rejected with validation error for slot conflict
        self.assertEqual(response2.status_code, 400)
        detail = str(response2.data.get("detail", ""))
        self.assertIn("Slot is already booked", detail)

    def test_availability_check_vs_actual_booking(self):
        """Availability check should match what happens on booking creation."""
        from apps.bookings.models import Booking

        now_local = timezone.now().astimezone(self.local_tz)
        # Book for tomorrow at 14:00 (within worker schedule 09:00-21:00)
        future_date = (now_local + timedelta(days=1)).date()
        future_time = self.local_tz.localize(datetime.combine(future_date, time(14, 0)))

        # User 1 creates booking
        response1 = self.client1.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address1.id,
        }, format="json")

        self.assertEqual(response1.status_code, 201)

        # User 2 checks availability for same slot - should be unavailable
        response_check = self.client2.post("/api/v1/bookings/check_availability/", {
            "address_id": self.address2.id,
            "service": self.service.id,
            "scheduled_at": future_time.isoformat(),
            "variant_id": self.variant.id,
            "booking_mode": "scheduled",
        }, format="json")

        self.assertEqual(response_check.status_code, 409)
        self.assertFalse(response_check.data["available"])

        # User 2 tries to create booking - should fail
        response2 = self.client2.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address2.id,
        }, format="json")

        self.assertEqual(response2.status_code, 400)

class WorkerOfferModelTest(TestCase):
    """Focused model and constraint tests for the WorkerOffer model."""

    def setUp(self):
        self.customer = User.objects.create_user(phone="+919876543200", password="password123")
        self.worker_user = User.objects.create_user(phone="+919876543201", password="password123")
        self.worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=4.5,
            acceptance_rate=95.0,
        )
        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = Service.objects.create(
            category=self.category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        self.variant = ServiceVariant.objects.create(
            service=self.service,
            title="Premium",
            price=500,
            mrp=600,
            duration_minutes=60,
            worker_payout=300,
        )
        city, _ = City.objects.get_or_create(name="Mumbai", defaults={"state": "Maharashtra", "booking_enabled": True})
        zone, _ = Zone.objects.get_or_create(name="Dadar", defaults={"city": city, "is_active": True})
        self.address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="Floor 2, Apt 301",
            landmark="Near XYZ Mall",
            full_address="123 Main Street, Near XYZ Mall, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=zone,
        )
        self.booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timezone.timedelta(days=1, hours=2),
            status=Booking.Status.PENDING,
        )

    def test_parent_order_offer_shows_sum_of_fixed_worker_payouts(self):
        from apps.bookings.serializers import WorkerOfferSerializer

        second_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timezone.timedelta(days=2),
            status=Booking.Status.PENDING,
            worker_payout_snapshot={
                "pricing_model": "fixed_service_payout_v1",
                "total": "125.00",
            },
        )
        self.booking.worker_payout_snapshot = {
            "pricing_model": "fixed_service_payout_v1",
            "total": "175.00",
        }
        self.booking.save(update_fields=["worker_payout_snapshot", "updated_at"])
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            subtotal=Decimal("1000.00"),
            total_amount=Decimal("1000.00"),
        )
        OrderItem.objects.create(
            order=order, booking=self.booking, quantity=1,
            line_subtotal=Decimal("500.00"), line_total=Decimal("500.00"),
        )
        OrderItem.objects.create(
            order=order, booking=second_booking, quantity=1,
            line_subtotal=Decimal("500.00"), line_total=Decimal("500.00"),
        )
        offer = WorkerOffer.objects.create(
            booking=self.booking,
            order=order,
            worker=self.worker,
            expires_at=timezone.now() + timezone.timedelta(hours=1),
        )

        self.assertEqual(WorkerOfferSerializer(offer).data["worker_payout"], "300.00")

    def test_parent_order_offer_does_not_fallback_when_fixed_snapshot_is_incomplete(self):
        from apps.bookings.serializers import WorkerOfferSerializer

        self.booking.worker_payout_snapshot = {
            "pricing_model": "fixed_service_payout_v1",
            "total": "175.00",
        }
        self.booking.save(update_fields=["worker_payout_snapshot", "updated_at"])
        second_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timezone.timedelta(days=2),
            status=Booking.Status.PENDING,
            worker_payout_snapshot={},
        )
        order = Order.objects.create(
            customer=self.customer, address=self.address,
            subtotal=Decimal("1000.00"), total_amount=Decimal("1000.00"),
        )
        OrderItem.objects.create(order=order, booking=self.booking, line_subtotal=500, line_total=500)
        OrderItem.objects.create(order=order, booking=second_booking, line_subtotal=500, line_total=500)
        offer = WorkerOffer.objects.create(
            booking=self.booking, order=order, worker=self.worker,
            expires_at=timezone.now() + timezone.timedelta(hours=1),
        )

        self.assertIsNone(WorkerOfferSerializer(offer).data["worker_payout"])

    def test_offer_defaults_to_pending(self):
        offer = WorkerOffer.objects.create(
            booking=self.booking,
            worker=self.worker,
            expires_at=timezone.now() + timezone.timedelta(minutes=5),
        )
        self.assertEqual(offer.status, WorkerOffer.Status.PENDING)
        self.assertIsNone(offer.responded_at)
        self.assertIsNone(offer.accepted_at)

    def test_unique_constraint_per_booking_worker(self):
        expires_at = timezone.now() + timezone.timedelta(minutes=5)
        WorkerOffer.objects.create(
            booking=self.booking,
            worker=self.worker,
            expires_at=expires_at,
        )
        with self.assertRaises(IntegrityError):
            WorkerOffer.objects.create(
                booking=self.booking,
                worker=self.worker,
                expires_at=expires_at,
            )

    def test_offer_status_choices(self):
        for status in WorkerOffer.Status.values:
            offer = WorkerOffer(
                booking=self.booking,
                worker=self.worker,
                status=status,
                expires_at=timezone.now() + timezone.timedelta(minutes=5),
            )
            try:
                offer.full_clean()
            except Exception:
                self.fail(f"Status '{status}' should be a valid WorkerOffer choice")

    def test_booking_has_no_assignment_until_accepted(self):
        """A booking created without assignment must raise RelatedObjectDoesNotExist."""
        with self.assertRaises(Booking.assignment.RelatedObjectDoesNotExist):
            _ = self.booking.assignment

    def test_offer_str_representation(self):
        offer = WorkerOffer.objects.create(
            booking=self.booking,
            worker=self.worker,
            expires_at=timezone.now() + timezone.timedelta(minutes=5),
        )
        self.assertIn(f"Booking #{self.booking.pk}", str(offer))
        self.assertIn(self.worker.user.phone, str(offer))

    def test_offer_expires_at_required(self):
        """expires_at is a required field with no default."""
        offer = WorkerOffer(
            booking=self.booking,
            worker=self.worker,
        )
        with self.assertRaises(Exception):
            offer.full_clean()


class WorkerJobLifecycleTest(BookingAPITestMixin, TestCase):
    """Test worker job lifecycle status transitions."""

    def _get_booking_time(self):
        """Get a booking time that falls within worker schedule (10:00-18:00)."""
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        future_date = (now_local + timedelta(days=1)).date()
        return local_tz.localize(datetime.combine(future_date, time(14, 0)))

    def setUp(self):
        from apps.workers.models import WorkerProfile, WorkerService, WorkerZone, WorkerSchedule

        self.customer_client = APIClient()
        self.worker_client = APIClient()

        self.customer = self._create_user("+919876543210")
        self.customer_client.force_authenticate(user=self.customer)

        self.worker_user = self._create_user("+919876543212")
        self.worker_client.force_authenticate(user=self.worker_user)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service, duration_minutes=60)
        self.address = self._create_address(self.customer)

        self.worker_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=4.5,
        )
        WorkerService.objects.create(worker=self.worker_profile, service=self.service)
        zone = self.address.zone
        WorkerZone.objects.create(worker=self.worker_profile, zone=zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=self.worker_profile,
                weekday=day,
                start_time="10:00:00",
                end_time="18:00:00",
                is_active=True,
            )

    def test_assigned_worker_can_share_location_with_booking_customer(self):
        from apps.bookings.models import Booking, BookingAssignment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=timezone.now() + timedelta(minutes=20),
            status=Booking.Status.ASSIGNED,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            accepted_at=timezone.now(),
            location_sharing_enabled=True,
        )

        update = self.worker_client.post(
            f"/api/v1/workers/jobs/{assignment.id}/location/",
            {"latitude": 24.5812, "longitude": 74.3294, "accuracy_m": 18.5},
            format="json",
        )
        self.assertEqual(update.status_code, 200, update.data)
        assignment.refresh_from_db()
        self.assertEqual(assignment.live_latitude, Decimal("24.5812"))
        self.assertEqual(assignment.live_longitude, Decimal("74.3294"))

        tracking = self.customer_client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertEqual(tracking.status_code, 200)
        self.assertTrue(tracking.data["location_is_fresh"])
        self.assertEqual(tracking.data["worker_latitude"], 24.5812)
        self.assertEqual(tracking.data["worker_longitude"], 74.3294)

    def test_unrelated_worker_cannot_update_assigned_job_location(self):
        from apps.bookings.models import Booking, BookingAssignment
        from apps.workers.models import WorkerProfile

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.ASSIGNED,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            accepted_at=timezone.now(),
        )
        other_user = self._create_user("+919876543219")
        WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=other_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        other_client = APIClient()
        other_client.force_authenticate(user=other_user)

        response = other_client.post(
            f"/api/v1/workers/jobs/{assignment.id}/location/",
            {"latitude": 24.5812, "longitude": 74.3294},
            format="json",
        )
        self.assertEqual(response.status_code, 404)

    def test_stale_worker_location_is_not_exposed_to_customer(self):
        from apps.bookings.models import Booking, BookingAssignment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.ASSIGNED,
        )
        BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            accepted_at=timezone.now(),
            live_latitude=Decimal("24.5812"),
            live_longitude=Decimal("74.3294"),
            live_location_updated_at=timezone.now() - timezone.timedelta(minutes=3),
        )

        response = self.customer_client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.data["location_is_fresh"])
        self.assertIsNone(response.data["worker_latitude"])
        self.assertIsNone(response.data["worker_longitude"])

    def test_terminal_booking_location_is_not_exposed(self):
        from apps.bookings.models import Booking, BookingAssignment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.DISPUTED,
        )
        BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            accepted_at=timezone.now(),
            live_latitude=Decimal("24.5812"),
            live_longitude=Decimal("74.3294"),
            live_location_updated_at=timezone.now(),
        )

        response = self.customer_client.get(f"/api/v1/bookings/{booking.id}/track/")
        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.data["location_is_fresh"])
        self.assertIsNone(response.data["worker_latitude"])

    def test_invalid_worker_coordinates_are_rejected(self):
        from apps.bookings.models import Booking, BookingAssignment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=timezone.now() + timedelta(minutes=20),
            status=Booking.Status.ASSIGNED,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            accepted_at=timezone.now(),
            location_sharing_enabled=True,
        )
        response = self.worker_client.post(
            f"/api/v1/workers/jobs/{assignment.id}/location/",
            {"latitude": 91, "longitude": 0},
            format="json",
        )
        self.assertEqual(response.status_code, 400)

    def test_worker_must_accept_job_before_sharing_location(self):
        from apps.bookings.models import Booking, BookingAssignment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.ASSIGNED,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
        )
        response = self.worker_client.post(
            f"/api/v1/workers/jobs/{assignment.id}/location/",
            {"latitude": 24.5812, "longitude": 74.3294},
            format="json",
        )
        self.assertEqual(response.status_code, 409)

    def test_worker_can_start_job(self):
        """Worker can mark a job as in progress."""
        from apps.bookings.models import Booking, BookingAssignment

        future_time = self._get_booking_time()
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=future_time,
            status=Booking.Status.ASSIGNED,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            accepted_at=timezone.now(),
        )

        start_resp = self._start_job_with_arrival_otp(
            self.worker_client, booking.id, self.customer
        )
        self.assertEqual(start_resp.status_code, 200, start_resp.data)
        self.assertEqual(start_resp.data["status"], "in_progress")

        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.IN_PROGRESS)

    def test_worker_can_complete_job(self):
        """Worker can mark a job as completed."""
        from apps.bookings.models import Booking, BookingAssignment

        future_time = self._get_booking_time()
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=future_time,
            status=Booking.Status.IN_PROGRESS,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
            started_at=timezone.now(),
            live_latitude=Decimal("24.5812"),
            live_longitude=Decimal("74.3294"),
            live_location_updated_at=timezone.now(),
        )

        from apps.bookings.models import BookingWorkEvidence
        BookingWorkEvidence.objects.create(
            booking=booking,
            worker=self.worker_profile,
            stage=BookingWorkEvidence.Stage.AFTER,
            image_path="test/booking-completion.jpg",
        )
        complete_resp = self.worker_client.post(f"/api/v1/bookings/{booking.id}/complete/", format="json")
        self.assertEqual(complete_resp.status_code, 200)
        self.assertTrue(complete_resp.data["otp_required"])
        self.assertEqual(complete_resp.data["status"] if "status" in complete_resp.data else "in_progress", "in_progress")

        notification = Notification.objects.get(
            user=self.customer,
            title="Share your service completion code",
        )
        completion_code = notification.data["completion_code"]
        self.assertRegex(completion_code, r"^[0-9]{4}$")
        verify_resp = self.worker_client.post(
            f"/api/v1/bookings/{booking.id}/complete/",
            {"otp": completion_code},
            format="json",
        )
        self.assertEqual(verify_resp.status_code, 200, verify_resp.data)
        self.assertEqual(verify_resp.data["status"], "completed")

        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.COMPLETED)
        assignment.refresh_from_db()
        self.assertIsNone(assignment.live_latitude)
        self.assertIsNone(assignment.live_longitude)
        self.assertIsNone(assignment.live_location_updated_at)

    def test_cannot_start_job_not_assigned(self):
        """Cannot start a job without assignment."""
        future_time = self._get_booking_time()
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=future_time,
            status=Booking.Status.ASSIGNED,
        )

        with self.assertRaises(Booking.assignment.RelatedObjectDoesNotExist):
            assignment = booking.assignment
            assignment.worker = self.worker_profile

    def test_cannot_complete_job_not_in_progress(self):
        """Cannot complete a job that's not in progress."""
        from apps.bookings.models import Booking, BookingAssignment

        future_time = self._get_booking_time()
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode="scheduled",
            scheduled_at=future_time,
            status=Booking.Status.PENDING,
        )
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=self.worker_profile,
        )

        complete_resp = self.worker_client.post(f"/api/v1/bookings/{booking.id}/complete/", format="json")
        self.assertEqual(complete_resp.status_code, 400)


class CustomerBookingWorkerAssignmentIntegrationTest(BookingAPITestMixin, TestCase):
    """Integration tests for the full customer booking -> worker assignment workflow."""

    def _get_booking_time(self):
        """Get a booking time that falls within worker schedule (10:00-18:00)."""
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        future_date = (now_local + timedelta(days=1)).date()
        return local_tz.localize(datetime.combine(future_date, time(14, 0)))

    def setUp(self):
        self.client = APIClient()
        self.customer = self._create_user("+919876543210")
        self.client.force_authenticate(user=self.customer)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service, duration_minutes=60)
        self.address = self._create_address(self.customer)

        # Worker schedule hours (matches service hours in create_worker_offers_for_booking)
        self.worker_schedule_start = "10:00:00"
        self.worker_schedule_end = "18:00:00"

        # Create worker1 - online, same zone, same service, available schedule
        self.worker1_user = User.objects.create_user(phone="+919876543220", name="Worker One")
        self.worker1_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker1_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
            is_online=True,
            rating_avg=4.5,
        )
        WorkerService.objects.create(worker=self.worker1_profile, service=self.service)
        WorkerZone.objects.create(worker=self.worker1_profile, zone=self.address.zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=self.worker1_profile,
                weekday=day,
                start_time=self.worker_schedule_start,
                end_time=self.worker_schedule_end,
                is_active=True,
            )

        # Create worker2 - online, same zone, same service, available schedule
        self.worker2_user = User.objects.create_user(phone="+919876543221", name="Worker Two")
        self.worker2_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker2_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
            is_online=True,
        )
        WorkerService.objects.create(worker=self.worker2_profile, service=self.service)
        WorkerZone.objects.create(worker=self.worker2_profile, zone=self.address.zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=self.worker2_profile,
                weekday=day,
                start_time=self.worker_schedule_start,
                end_time=self.worker_schedule_end,
                is_active=True,
            )

        # Create worker3 - should NOT receive offer (offline)
        self.worker3_user = User.objects.create_user(phone="+919876543222", name="Worker Three")
        self.worker3_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker3_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
            is_online=False,
        )
        WorkerService.objects.create(worker=self.worker3_profile, service=self.service)
        WorkerZone.objects.create(worker=self.worker3_profile, zone=self.address.zone)

    def test_1_customer_creates_booking_pending(self):
        """Customer can create a booking with PENDING status."""
        future_time = self._get_booking_time()

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data["status"], "pending")
        self.assertIn("id", response.data)

    def test_2_customer_confirms_booking_creates_offers(self):
        """Customer confirming a booking creates worker offers."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        # Create booking
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))

        # Confirm booking
        # Advance settlement is the only dispatch trigger for this parent order.

        # Check that offers were created for eligible workers
        offers = WorkerOffer.objects.filter(booking_id=booking_id, status=WorkerOffer.Status.PENDING)
        self.assertEqual(offers.count(), 2)  # worker1 and worker2 are online

        # Verify worker3 has no offer (offline)
        self.assertFalse(WorkerOffer.objects.filter(booking_id=booking_id, worker=self.worker3_profile).exists())

    def test_3_worker_accepts_offer_creates_assignment(self):
        """Worker accepting an offer creates assignment and updates booking status."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        # Create and confirm booking
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Get the offer for worker1
        offer = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)

        # Worker accepts offer
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        accept_resp = worker_client.post(f"/api/v1/workers/offers/{offer.id}/accept/", format="json")

        self.assertEqual(accept_resp.status_code, 200)
        self.assertEqual(accept_resp.data["status"], "accepted")

        # Verify assignment created
        from apps.bookings.models import BookingAssignment
        booking = Booking.objects.get(id=booking_id)
        assignment = booking.assignment
        self.assertIsNotNone(assignment)
        self.assertEqual(assignment.worker, self.worker1_profile)

        # Verify booking status updated to ASSIGNED
        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.ASSIGNED)

    def test_4_other_workers_cannot_accept_assigned_booking(self):
        """Other workers cannot accept an offer for a booking already assigned."""
        from apps.bookings.models import WorkerOffer, BookingAssignment

        future_time = self._get_booking_time()

        # Create and confirm booking
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Worker1 accepts
        offer1 = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)
        worker1_client = APIClient()
        worker1_client.force_authenticate(user=self.worker1_user)
        worker1_client.post(f"/api/v1/workers/offers/{offer1.id}/accept/", format="json")

        # Worker2 tries to accept (should fail)
        offer2 = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker2_profile)
        worker2_client = APIClient()
        worker2_client.force_authenticate(user=self.worker2_user)
        accept_resp = worker2_client.post(f"/api/v1/workers/offers/{offer2.id}/accept/", format="json")

        self.assertEqual(accept_resp.status_code, 400)
        self.assertIn("already been assigned", accept_resp.data["detail"].lower())

    def test_5_customer_sees_assigned_worker(self):
        """Customer can see the assigned worker in booking details."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Worker accepts
        offer = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        worker_client.post(f"/api/v1/workers/offers/{offer.id}/accept/", format="json")

        # Customer views booking details
        detail_resp = self.client.get(f"/api/v1/bookings/{booking_id}/")
        self.assertEqual(detail_resp.status_code, 200)

        # Check assignment is visible
        self.assertIn("assignment", detail_resp.data)
        self.assertIsNotNone(detail_resp.data["assignment"])
        self.assertEqual(detail_resp.data["assignment"]["worker"], self.worker1_profile.id)
        self.assertEqual(detail_resp.data["status"], "assigned")

    def test_6_customer_cancels_booking_cancels_offers(self):
        """Customer cancelling booking cancels all pending offers."""
        from apps.bookings.models import WorkerOffer, Booking

        future_time = self._get_booking_time()

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Verify offers created
        self.assertEqual(WorkerOffer.objects.filter(booking_id=booking_id).count(), 2)

        # Customer cancels
        cancel_resp = self.client.post(f"/api/v1/bookings/{booking_id}/cancel/", {
            "reason": "Change of mind"
        }, format="json")

        self.assertEqual(cancel_resp.status_code, 200)

        # Verify booking is cancelled
        booking = Booking.objects.get(id=booking_id)
        self.assertEqual(booking.status, Booking.Status.CANCELLED)

        # Cancellation withdraws all pending offers immediately.
        for offer in WorkerOffer.objects.filter(booking_id=booking_id):
            self.assertEqual(offer.status, WorkerOffer.Status.WITHDRAWN)

    def test_customer_cancellation_withdraws_accepted_worker_offer(self):
        from apps.bookings.models import WorkerOffer, Booking

        future_time = self._get_booking_time()
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")
        self.assertEqual(create_resp.status_code, 201, create_resp.data)

        booking = Booking.objects.get(pk=create_resp.data["id"])
        self._mark_advance_paid_and_dispatch(booking)
        offer = WorkerOffer.objects.get(
            booking=booking, worker=self.worker1_profile
        )
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        accepted = worker_client.post(
            f"/api/v1/workers/offers/{offer.pk}/accept/", format="json"
        )
        self.assertEqual(accepted.status_code, 200, accepted.data)

        cancelled = self.client.post(
            f"/api/v1/bookings/{booking.pk}/cancel/",
            {"reason": "Change of plans"},
            format="json",
        )
        self.assertEqual(cancelled.status_code, 200, cancelled.data)

        offer.refresh_from_db()
        booking.refresh_from_db()
        self.assertEqual(offer.status, WorkerOffer.Status.WITHDRAWN)
        self.assertEqual(booking.status, Booking.Status.CANCELLED)
        self.assertFalse(BookingAssignment.objects.filter(booking=booking).exists())

    def test_7_worker_starts_assigned_job(self):
        """Assigned worker can start the job."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Worker accepts
        offer = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        worker_client.post(f"/api/v1/workers/offers/{offer.id}/accept/", format="json")

        # Worker starts job
        start_resp = self._start_job_with_arrival_otp(
            worker_client, booking_id, self.customer
        )
        self.assertEqual(start_resp.status_code, 200, start_resp.data)
        self.assertEqual(start_resp.data["status"], "in_progress")

    def test_8_worker_completes_job(self):
        """Assigned worker can complete the job."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Worker accepts and starts
        offer = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        worker_client.post(f"/api/v1/workers/offers/{offer.id}/accept/", format="json")
        start_resp = self._start_job_with_arrival_otp(
            worker_client, booking_id, self.customer
        )
        self.assertEqual(start_resp.status_code, 200, start_resp.data)

        # Completion cannot proceed until an after-work photo has been captured.
        complete_resp = worker_client.post(f"/api/v1/bookings/{booking_id}/complete/", format="json")
        self.assertEqual(complete_resp.status_code, 409, complete_resp.data)
        from apps.bookings.models import BookingWorkEvidence
        BookingWorkEvidence.objects.create(
            booking_id=booking_id,
            worker=self.worker1_profile,
            stage=BookingWorkEvidence.Stage.AFTER,
            image_path="test/booking-completion.jpg",
        )

        # First request issues the customer-shared completion OTP.
        complete_resp = worker_client.post(f"/api/v1/bookings/{booking_id}/complete/", format="json")
        self.assertEqual(complete_resp.status_code, 200, complete_resp.data)
        self.assertTrue(complete_resp.data["otp_required"])

        otp_notice = Notification.objects.filter(
            user=self.customer,
            data__purpose="service_completion_otp",
            data__booking_id=booking_id,
        ).latest("created_at")
        completion_code = otp_notice.data["completion_code"]
        self.assertRegex(completion_code, r"^[0-9]{4}$")

        # Worker submits the code shared by the customer.
        verified_resp = worker_client.post(
            f"/api/v1/bookings/{booking_id}/complete/",
            {"otp": completion_code},
            format="json",
        )
        self.assertEqual(verified_resp.status_code, 200, verified_resp.data)
        self.assertEqual(verified_resp.data["status"], "completed")

    def test_9_customer_sees_completed_status(self):
        """Customer sees updated lifecycle after service completion."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Worker accepts and completes
        offer = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        worker_client.post(f"/api/v1/workers/offers/{offer.id}/accept/", format="json")
        worker_client_response = self._start_job_with_arrival_otp(
            worker_client, booking_id, self.customer
        )
        self.assertEqual(worker_client_response.status_code, 200, worker_client_response.data)
        from apps.bookings.models import BookingWorkEvidence
        BookingWorkEvidence.objects.create(
            booking_id=booking_id,
            worker=self.worker1_profile,
            stage=BookingWorkEvidence.Stage.AFTER,
            image_path="test/booking-completion.jpg",
        )
        otp_response = worker_client.post(
            f"/api/v1/bookings/{booking_id}/complete/", format="json"
        )
        self.assertEqual(otp_response.status_code, 200, otp_response.data)
        self.assertTrue(otp_response.data["otp_required"])

        otp_notice = Notification.objects.filter(
            user=self.customer,
            data__purpose="service_completion_otp",
            data__booking_id=booking_id,
        ).latest("created_at")
        completion_code = otp_notice.data["completion_code"]
        self.assertRegex(completion_code, r"^[0-9]{4}$")
        verified_response = worker_client.post(
            f"/api/v1/bookings/{booking_id}/complete/",
            {"otp": completion_code},
            format="json",
        )
        self.assertEqual(verified_response.status_code, 200, verified_response.data)
        self.assertEqual(verified_response.data["status"], "completed")

        # Customer checks status
        detail_resp = self.client.get(f"/api/v1/bookings/{booking_id}/")
        self.assertEqual(detail_resp.data["status"], "completed")
        self.assertIsNotNone(detail_resp.data["completed_at"])

    def test_10_customer_cannot_start_others_booking(self):
        """Customer cannot start a booking they don't own."""
        from apps.bookings.models import WorkerOffer

        other_customer = self._create_user("+919876543211")
        future_time = self._get_booking_time()

        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]
        self._mark_advance_paid_and_dispatch(Booking.objects.get(pk=booking_id))
        # The verified-advance fixture above is the dispatch trigger; individual
        # confirmation is intentionally not available for parent-order bookings.

        # Worker accepts
        offer = WorkerOffer.objects.get(booking_id=booking_id, worker=self.worker1_profile)
        worker_client = APIClient()
        worker_client.force_authenticate(user=self.worker1_user)
        worker_client.post(f"/api/v1/workers/offers/{offer.id}/accept/", format="json")
        worker_started = self._start_job_with_arrival_otp(
            worker_client, booking_id, self.customer
        )
        self.assertEqual(worker_started.status_code, 200, worker_started.data)

        # Customer tries to start (should fail)
        start_resp = self.client.post(f"/api/v1/bookings/{booking_id}/start/", format="json")
        self.assertEqual(start_resp.status_code, 403)


class AutoDispatchOnBookingCreationTest(BookingAPITestMixin, TestCase):
    """Tests for auto-dispatch of worker offers on booking creation."""

    def _get_booking_time(self):
        """Get a booking time that falls within worker schedule (10:00-18:00)."""
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        future_date = (now_local + timedelta(days=1)).date()
        return local_tz.localize(datetime.combine(future_date, time(14, 0)))

    def setUp(self):
        self.client = APIClient()
        self.customer = self._create_user("+919876543310")
        self.client.force_authenticate(user=self.customer)

        self.category = Category.objects.create(title="Cleaning", slug="cleaning")
        self.service = self._create_service(self.category)
        self.variant = self._create_variant(self.service, duration_minutes=60)
        self.address = self._create_address(self.customer)

        # Worker schedule hours
        self.worker_schedule_start = "10:00:00"
        self.worker_schedule_end = "18:00:00"

        # Create eligible worker
        self.worker_user = User.objects.create_user(phone="+919876543320", name="Eligible Worker")
        self.worker_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=4.5,
        )
        WorkerService.objects.create(worker=self.worker_profile, service=self.service)
        WorkerZone.objects.create(worker=self.worker_profile, zone=self.address.zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=self.worker_profile,
                weekday=day,
                start_time=self.worker_schedule_start,
                end_time=self.worker_schedule_end,
                is_active=True,
            )

    def test_offers_wait_for_verified_advance_payment(self):
        """Booking creation must not notify workers before the advance is captured."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        # Create booking via API
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 201)
        booking_id = response.data["id"]

        offers = WorkerOffer.objects.filter(booking_id=booking_id)
        self.assertEqual(offers.count(), 0)

    def test_booking_is_pending_after_creation(self):
        """Booking status should be PENDING after creation."""
        from apps.bookings.models import Booking

        future_time = self._get_booking_time()

        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        self.assertEqual(response.status_code, 201)
        booking = Booking.objects.get(id=response.data["id"])
        self.assertEqual(booking.status, Booking.Status.PENDING)

    def test_advance_payment_dispatches_once(self):
        """A verified advance dispatches once; repeated dispatch calls do not duplicate offers."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        # Create booking (offers created automatically)
        create_resp = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = create_resp.data["id"]

        # No offer exists before server-verified advance payment.
        initial_offers = WorkerOffer.objects.filter(booking_id=booking_id)
        self.assertEqual(initial_offers.count(), 0)
        booking = Booking.objects.get(pk=booking_id)
        self._mark_advance_paid_and_dispatch(booking)
        from apps.bookings.dispatcher import DispatcherService
        DispatcherService.dispatch_offers(booking)
        self.assertEqual(WorkerOffer.objects.filter(booking_id=booking_id).count(), 1)

    def test_offers_exclude_ineligible_workers(self):
        """Offers should only be created for eligible workers."""
        from apps.bookings.models import WorkerOffer

        future_time = self._get_booking_time()

        # Create offline worker (ineligible)
        offline_worker_user = User.objects.create_user(phone="+919876543321", name="Offline Worker")
        offline_worker_profile = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=offline_worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=False,  # Offline - ineligible
        )
        WorkerService.objects.create(worker=offline_worker_profile, service=self.service)
        WorkerZone.objects.create(worker=offline_worker_profile, zone=self.address.zone)

        # Create booking
        response = self.client.post("/api/v1/bookings/", {
            "service": self.service.id,
            "variant": self.variant.id,
            "booking_mode": "scheduled",
            "scheduled_at": future_time.isoformat(),
            "address_id": self.address.id,
        }, format="json")

        booking_id = response.data["id"]

        booking = Booking.objects.get(pk=booking_id)
        self._mark_advance_paid_and_dispatch(booking)
        offers = WorkerOffer.objects.filter(booking_id=booking_id)
        self.assertEqual(offers.count(), 1)
        self.assertEqual(offers.first().worker, self.worker_profile)


class OfferExpiryTaskTest(TestCase):
    """Tests for the expire_pending_offers Celery task."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543310",
            password="password123"
        )

    def test_pending_offer_stays_available_until_scheduled_service_time(self):
        """A pending offer remains active while its scheduled service is in the future."""
        from apps.bookings.tasks import expire_pending_offers

        # Create a booking with offers
        city = City.objects.create(name="Mumbai", state="Maharashtra", booking_enabled=True)
        zone = Zone.objects.create(name="Dadar", city=city, is_active=True)
        category = Category.objects.create(title="Cleaning", slug="cleaning")
        service = Service.objects.create(
            category=category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        variant = ServiceVariant.objects.create(
            service=service,
            title="Premium",
            price=500,
            mrp=600,
            duration_minutes=60,
            worker_payout=300,
        )
        address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="Floor 2, Apt 301",
            full_address="123 Main Street, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=zone,
        )
        worker_user = User.objects.create_user(phone="+919876543311", password="password123")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        booking = Booking.objects.create(
            customer=self.customer,
            address=address,
            service=service,
            variant=variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.PENDING,
        )

        # Create an expired offer (expires_at in the past)
        offer = WorkerOffer.objects.create(
            booking=booking,
            worker=worker,
            expires_at=booking.scheduled_at,
        )

        self.assertEqual(offer.status, WorkerOffer.Status.PENDING)

        count = expire_pending_offers()

        offer.refresh_from_db()
        self.assertEqual(offer.status, WorkerOffer.Status.PENDING)
        self.assertIsNone(offer.responded_at)
        self.assertEqual(count, 0)

    def test_expire_pending_offers_does_not_expire_accepted_offers(self):
        """ACCEPTED offers should not be affected."""
        from apps.bookings.tasks import expire_pending_offers

        customer = User.objects.create_user(
            phone="+919876543312",
            password="password123"
        )
        city = City.objects.create(name="Mumbai", state="Maharashtra", booking_enabled=True)
        zone = Zone.objects.create(name="Dadar", city=city, is_active=True)
        category = Category.objects.create(title="Cleaning", slug="cleaning2")
        service = Service.objects.create(
            category=category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        variant = ServiceVariant.objects.create(
            service=service,
            title="Premium",
            price=500,
            mrp=600,
            duration_minutes=60,
            worker_payout=300,
        )
        address = Address.objects.create(
            user=customer,
            label="home",
            house_details="Floor 2, Apt 301",
            full_address="123 Main Street, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=zone,
        )
        worker_user = User.objects.create_user(phone="+919876543313", password="password123")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        booking = Booking.objects.create(
            customer=customer,
            address=address,
            service=service,
            variant=variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.CONFIRMED,
        )

        # Create an already accepted offer with expired date
        offer = WorkerOffer.objects.create(
            booking=booking,
            worker=worker,
            status=WorkerOffer.Status.ACCEPTED,
            expires_at=timezone.now() - timezone.timedelta(hours=1),
        )

        self.assertEqual(offer.status, WorkerOffer.Status.ACCEPTED)

        # Run the task
        count = expire_pending_offers()

        # Verify the accepted offer was NOT changed
        offer.refresh_from_db()
        self.assertEqual(offer.status, WorkerOffer.Status.ACCEPTED)
        self.assertIsNone(offer.responded_at)
        self.assertEqual(count, 0)

    def test_pending_offer_expires_once_scheduled_service_time_has_arrived(self):
        """Repeated task runs expire a pending offer once, at its service time."""
        from apps.bookings.tasks import expire_pending_offers

        # Create pending expired offers
        city = City.objects.create(name="Delhi", state="Delhi")
        zone = Zone.objects.create(name="Connaught Place", city=city, is_active=True)
        category = Category.objects.create(title="Cleaning", slug="cleaning-id")
        service = Service.objects.create(
            category=category,
            title="Deep Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        customer = User.objects.create_user(phone="+919876543410", password="password123")
        address = Address.objects.create(
            user=customer,
            label="home",
            house_details="Apt 101",
            full_address="123 Main Street, Delhi 110001",
            latitude=28.6139,
            longitude=77.2090,
            zone=zone,
        )
        worker_user = User.objects.create_user(phone="+919876543411", password="password123")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        booking = Booking.objects.create(
            customer=customer,
            address=address,
            service=service,
            scheduled_at=timezone.now() - timezone.timedelta(minutes=30),
            status=Booking.Status.PENDING,
        )

        offer = WorkerOffer.objects.create(
            booking=booking,
            worker=worker,
            expires_at=booking.scheduled_at,
        )

        first_count = expire_pending_offers()
        second_count = expire_pending_offers()

        offer.refresh_from_db()
        self.assertEqual(first_count, 1)
        self.assertEqual(second_count, 0)
        self.assertEqual(offer.status, WorkerOffer.Status.EXPIRED)
        self.assertIsNotNone(offer.responded_at)


class FailedDispatchRetryTaskTest(TestCase):
    """Tests for the retry_failed_dispatches Celery task."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543510",
            password="password123"
        )
        self.city = City.objects.create(name="Mumbai", state="Maharashtra", booking_enabled=True)
        self.zone = Zone.objects.create(name="Dadar", city=self.city, is_active=True, boundary=Zone.Boundary.RADIUS,
                                        latitude=19.076, longitude=72.8777, coverage_radius_meters=3000)
        self.category = Category.objects.create(title="Cleaning", slug="cleaning-fail")
        self.service = Service.objects.create(
            category=self.category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        self.variant = ServiceVariant.objects.create(
            service=self.service,
            title="Premium",
            price=500,
            mrp=600,
            duration_minutes=60,
            worker_payout=300,
        )
        self.address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="Floor 2, Apt 301",
            full_address="123 Main Street, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=self.zone,
        )

    def test_retry_failed_dispatches_creates_new_offers(self):
        """Bookings with expired offers should get new offers."""
        from apps.bookings.tasks import retry_failed_dispatches

        # Create an approved worker with the right service, zone, and schedule
        worker_user = User.objects.create_user(phone="+919876543511", password="password123")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=self.zone)
        # Add schedule for tomorrow (weekday check)
        weekday = (timezone.now() + timezone.timedelta(days=1)).weekday()
        WorkerSchedule.objects.create(
            worker=worker,
            weekday=weekday,
            start_time="09:00:00",
            end_time="18:00:00",
        )

        # Create a confirmed booking with no assignment
        # Schedule within worker hours (09:00-18:00). Use 10:00 local time tomorrow.
        from datetime import time as dtime
        tomorrow = (timezone.now() + timezone.timedelta(days=1)).date()
        scheduled_at_local = timezone.make_aware(
            timezone.datetime.combine(tomorrow, dtime(10, 0))
        )
        scheduled_at_utc = timezone.localtime(scheduled_at_local, timezone.UTC)

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            variant=self.variant,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=scheduled_at_utc,
            status=Booking.Status.CONFIRMED,
        )
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_advance_captured", paid_at=timezone.now(),
        )

        # Run the task
        batch_count = retry_failed_dispatches()

        # Verify new offers were created
        self.assertGreater(batch_count, 0)
        offers = WorkerOffer.objects.filter(booking=booking)
        self.assertGreater(offers.count(), 0)

    def test_no_redispatch_for_assigned_bookings(self):
        """Assigned bookings should not be redispatched."""
        from apps.bookings.tasks import retry_failed_dispatches

        worker_user = User.objects.create_user(phone="+919876543511", password="password123")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=self.zone)

        # Create an assigned booking
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        BookingAssignment.objects.create(
            booking=booking,
            worker=worker,
        )

        # Run the task
        batch_count = retry_failed_dispatches()

        # Verify no duplicate offers for assigned booking
        self.assertEqual(batch_count, 0)
        offers = WorkerOffer.objects.filter(booking=booking)
        self.assertEqual(offers.count(), 0)

    def test_no_redispatch_for_cancelled_bookings(self):
        """Cancelled bookings should not be redispatched."""
        from apps.bookings.tasks import retry_failed_dispatches

        # Create a cancelled booking
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.CANCELLED,
        )

        # Run the task
        batch_count = retry_failed_dispatches()

        # Verify no offers created for cancelled booking
        self.assertEqual(batch_count, 0)
        offers = WorkerOffer.objects.filter(booking=booking)
        self.assertEqual(offers.count(), 0)

    def test_no_redispatch_when_pending_offers_exist(self):
        """Bookings with pending offers should not be redispatched."""
        from apps.bookings.tasks import retry_failed_dispatches

        worker_user = User.objects.create_user(phone="+919876543512", password="password123")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=self.zone)
        WorkerSchedule.objects.create(
            worker=worker,
            weekday=0,  # Monday
            start_time="09:00:00",
            end_time="18:00:00",
        )

        # Create a confirmed booking with a pending offer
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.CONFIRMED,
        )
        offer = WorkerOffer.objects.create(
            booking=booking,
            worker=worker,
            expires_at=timezone.now() + timezone.timedelta(hours=1),
        )

        # Run the task
        batch_count = retry_failed_dispatches()

        # Verify no new offers created (pending offer exists)
        self.assertEqual(batch_count, 0)
        all_offers = WorkerOffer.objects.filter(booking=booking)
        self.assertEqual(all_offers.count(), 1)  # Only the original offer


class PaymentTimeoutTaskTest(TestCase):
    """Tests for the timeout_pending_payments Celery task."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543610",
            password="password123"
        )
        self.city = City.objects.create(name="Mumbai", state="Maharashtra", booking_enabled=True)
        self.zone = Zone.objects.create(name="Dadar", city=self.city, is_active=True, boundary=Zone.Boundary.RADIUS,
                                        latitude=19.076, longitude=72.8777, coverage_radius_meters=3000)
        self.category = Category.objects.create(title="Cleaning", slug="cleaning-pmt")
        self.service = Service.objects.create(
            category=self.category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        self.address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="Floor 2, Apt 301",
            full_address="123 Main Street, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=self.zone,
        )

    def test_payment_timeout_marks_payment_failed(self):
        """PENDING payments past timeout should be marked FAILED."""
        from apps.bookings.tasks import timeout_pending_payments
        from apps.payments.models import Payment

        # Create a booking with a pending payment
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.CONFIRMED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_test123",
        )

        # Manually set creation time to 10 minutes ago (past 5 min timeout)
        payment.created_at = timezone.now() - timezone.timedelta(minutes=10)
        payment.save()

        # Run the task
        count = timeout_pending_payments()

        # Verify payment was marked failed
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.FAILED)
        self.assertEqual(count, 1)

    def test_successful_payment_not_timed_out(self):
        """PAID payments should not be affected."""
        from apps.bookings.tasks import timeout_pending_payments
        from apps.payments.models import Payment

        # Create a booking with a PAID payment
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            razorpay_order_id="order_test456",
            razorpay_payment_id="pay_test456",
            paid_at=timezone.now() - timezone.timedelta(minutes=5),
        )

        # Run the task
        count = timeout_pending_payments()

        # Verify payment status unchanged
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(count, 0)

    def test_repeated_timeout_is_idempotent(self):
        """Running timeout task multiple times should be safe."""
        from apps.bookings.tasks import timeout_pending_payments
        from apps.payments.models import Payment

        # Create an expired pending payment
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.CONFIRMED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_test789",
        )
        payment.created_at = timezone.now() - timezone.timedelta(minutes=15)
        payment.save()

        # Run the task twice
        timeout_pending_payments()
        timeout_pending_payments()

        # Verify payment is still failed (not double-counted)
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.FAILED)

    def test_payment_timeout_releases_assigned_worker(self):
        """ASSIGNED bookings with timeout should release worker and revert to PENDING."""
        from apps.bookings.tasks import timeout_pending_payments
        from apps.payments.models import Payment
        from apps.bookings.models import BookingAssignment, WorkerOffer

        # Create a worker and approve them
        worker_user = User.objects.create_user(phone="+919876543620", password="password123")
        category = Category.objects.create(title="Cleaning", slug="cleaning-release")
        service = Service.objects.create(
            category=category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=4.5
        )
        WorkerService.objects.create(worker=worker, service=service)
        WorkerZone.objects.create(worker=worker, zone=self.zone)
        WorkerSchedule.objects.create(
            worker=worker,
            weekday=timezone.now().weekday(),
            is_active=True,
            start_time=time(10, 0),
            end_time=time(18, 0)
        )

        # Create a scheduled_at time within worker's schedule
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        future_date = (now_local + timedelta(days=1)).date()
        booking_time = local_tz.localize(datetime.combine(future_date, time(14, 0)))

        # Create an ASSIGNED booking with pending payment
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=service,
            scheduled_at=booking_time,
            status=Booking.Status.ASSIGNED,
        )

        # Create an accepted offer for the worker
        offer = WorkerOffer.objects.create(
            booking=booking,
            worker=worker,
            status=WorkerOffer.Status.ACCEPTED,
            expires_at=timezone.now() + timezone.timedelta(minutes=5)
        )

        # Create assignment (BookingAssignment doesn't have offer field)
        assignment = BookingAssignment.objects.create(
            booking=booking,
            worker=worker,
        )

        # Create a pending payment
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_release_test",
        )
        payment.created_at = timezone.now() - timezone.timedelta(minutes=10)
        payment.save()

        # Run the task
        count = timeout_pending_payments()

        # Verify payment was marked failed
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.FAILED)

        # Verify booking status reverted to PENDING
        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.PENDING)

        # Verify offer was withdrawn
        offer.refresh_from_db()
        self.assertEqual(offer.status, WorkerOffer.Status.WITHDRAWN)

        # Verify assignment was deleted
        self.assertFalse(BookingAssignment.objects.filter(booking=booking).exists())

        # Verify notifications were sent
        self.assertEqual(Notification.objects.filter(
            user=self.customer,
            type=Notification.Type.PAYMENT_TIMEOUT
        ).count(), 1)

        self.assertEqual(Notification.objects.filter(
            user=worker_user,
            type=Notification.Type.WORKER_OFFER_WITHDRAWN
        ).count(), 1)

        self.assertEqual(count, 1)


class DispatcherServiceTest(TestCase):
    """Tests for DispatcherService worker offer dispatch."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543630",
            password="password123"
        )
        self.city = City.objects.create(name="Mumbai", state="Maharashtra", booking_enabled=True)
        self.zone = Zone.objects.create(name="Dadar", city=self.city, is_active=True, boundary=Zone.Boundary.RADIUS,
                                        latitude=19.076, longitude=72.8777, coverage_radius_meters=3000)
        self.category = Category.objects.create(title="Cleaning", slug="cleaning-dispatcher")
        self.service = Service.objects.create(
            category=self.category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        self.address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="Floor 2, Apt 301",
            full_address="123 Main Street, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=self.zone,
        )

    def _get_booking_time(self):
        """Get a booking time that falls within worker schedule (10:00-18:00)."""
        local_tz = pytz.timezone('Asia/Kolkata')
        now_local = timezone.now().astimezone(local_tz)
        future_date = (now_local + timedelta(days=1)).date()
        return local_tz.localize(datetime.combine(future_date, time(14, 0)))

    def _create_eligible_worker(self, rating=4.0, suffix=""):
        """Helper to create an eligible worker."""
        from apps.workers.models import WorkerProfile, WorkerZone, WorkerSchedule

        worker_user = User.objects.create_user(
            phone=f"+919876543{suffix}", password="password123"
        )
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
            rating_avg=rating
        )
        # Create WorkerService to associate service
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=self.zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=worker,
                weekday=day,
                is_active=True,
                start_time=time(10, 0),
                end_time=time(18, 0),
            )
        return worker

    def test_dispatcher_offers_all_eligible_workers_simultaneously(self):
        """Launch dispatch offers every eligible worker in the same pass."""
        from apps.bookings.dispatcher import DispatcherService

        # Create 10 workers; the launch policy offers all eligible workers.
        for i in range(10):
            self._create_eligible_worker(suffix=f"3{i}", rating=4.0)

        # Create a PENDING booking with proper time
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )

        # Dispatch offers
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_advance_captured", paid_at=timezone.now(),
        )
        offers = DispatcherService.dispatch_offers(booking)

        # The configured launch policy offers every eligible worker.
        self.assertEqual(len(offers), 10)
        self.assertEqual(WorkerOffer.objects.filter(booking=booking).count(), 10)

    def test_dispatcher_only_blocks_approved_worker_leave(self):
        """Pending/rejected/cancelled/expired leave must not block dispatch."""
        from apps.bookings.dispatcher import DispatcherService

        statuses = (
            WorkerLeave.Status.APPROVED,
            WorkerLeave.Status.PENDING,
            WorkerLeave.Status.REJECTED,
            WorkerLeave.Status.CANCELLED,
            WorkerLeave.Status.EXPIRED,
        )
        workers = {}
        for index, leave_status in enumerate(statuses):
            worker = self._create_eligible_worker(suffix=f"70{index}")
            workers[leave_status] = worker
            WorkerLeave.objects.create(
                worker=worker,
                start_at=self._get_booking_time() - timedelta(hours=1),
                end_at=self._get_booking_time() + timedelta(hours=1),
                status=leave_status,
            )

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_leave_status_dispatch", paid_at=timezone.now(),
        )

        offers = DispatcherService.dispatch_offers(booking)
        offered_worker_ids = {offer.worker_id for offer in offers}
        self.assertNotIn(workers[WorkerLeave.Status.APPROVED].pk, offered_worker_ids)
        for leave_status in (
            WorkerLeave.Status.PENDING,
            WorkerLeave.Status.REJECTED,
            WorkerLeave.Status.CANCELLED,
            WorkerLeave.Status.EXPIRED,
        ):
            self.assertIn(workers[leave_status].pk, offered_worker_ids)

    def test_dispatcher_limits_to_batch_size(self):
        """DispatcherService should respect batch_size parameter."""
        from apps.bookings.dispatcher import DispatcherService

        # Create only 3 eligible workers
        for i in range(3):
            self._create_eligible_worker(suffix=f"4{i}")

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )

        # Dispatch with batch_size=2
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_advance_captured", paid_at=timezone.now(),
        )
        offers = DispatcherService.dispatch_offers(booking, batch_size=2)

        # Should create only 2 offers
        self.assertEqual(len(offers), 2)

    def test_dispatcher_excludes_unavailable_workers(self):
        """Offline approved workers receive alerts. Unapproved workers do not."""
        from apps.bookings.dispatcher import DispatcherService

        # Create an online, approved worker who should receive offer
        online_worker = self._create_eligible_worker(rating=4.5, suffix="50")

        # Create an approved offline worker
        offline_user = User.objects.create_user(
            phone="+919876543651", password="password123"
        )
        offline_worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=offline_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=False,  # OFFLINE
            rating_avg=5.0
        )
        WorkerService.objects.create(worker=offline_worker, service=self.service)
        WorkerZone.objects.create(worker=offline_worker, zone=self.zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=offline_worker,
                weekday=day,
                is_active=True,
                start_time=time(10, 0),
                end_time=time(18, 0),
            )

        # Create a disapproved worker (should be excluded)
        disapproved_user = User.objects.create_user(
            phone="+919876543652", password="password123"
        )
        disapproved_worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=disapproved_user,
            status=WorkerProfile.Status.PENDING,  # Not APPROVED yet
            is_online=True,
            rating_avg=5.0
        )
        WorkerService.objects.create(worker=disapproved_worker, service=self.service)
        WorkerZone.objects.create(worker=disapproved_worker, zone=self.zone)
        for day in range(7):
            WorkerSchedule.objects.create(
                worker=disapproved_worker,
                weekday=day,
                is_active=True,
                start_time=time(10, 0),
                end_time=time(18, 0),
            )

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )

        # Dispatch offers
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_advance_captured", paid_at=timezone.now(),
        )
        offers = DispatcherService.dispatch_offers(booking)

        self.assertCountEqual([offer.worker for offer in offers], [online_worker, offline_worker])

    def test_dispatcher_sorts_by_rating(self):
        """DispatcherService should sort eligible workers by rating descending."""
        from apps.bookings.dispatcher import DispatcherService

        # Create 5 workers with different ratings
        ratings = [3.0, 5.0, 4.0, 4.5, 2.0]

        for i, rating in enumerate(ratings):
            self._create_eligible_worker(rating=rating, suffix=f"6{i}")

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )

        # Dispatch offers
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_advance_captured", paid_at=timezone.now(),
        )
        offers = DispatcherService.dispatch_offers(booking)

        # Offers should be sorted by rating (descending): 5.0, 4.5, 4.0, 3.0, 2.0
        expected_order = [5.0, 4.5, 4.0, 3.0, 2.0]
        actual_ratings = [float(offers[i].worker.rating_avg) for i in range(len(offers))]
        self.assertEqual(actual_ratings, expected_order)


    def test_dispatcher_offers_all_exactly_eligible_workers_regardless_of_service_breadth(self):
        from apps.bookings.dispatcher import DispatcherService

        dedicated = self._create_eligible_worker(rating=3.0, suffix="81")
        related = self._create_eligible_worker(rating=5.0, suffix="82")
        multi_category = self._create_eligible_worker(rating=4.5, suffix="83")

        same_root_child = Category.objects.create(
            parent=self.category,
            title="Window Cleaning",
            slug="dispatcher-window-cleaning",
        )
        related_service = Service.objects.create(
            category=same_root_child,
            title="Window Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        other_root = Category.objects.create(
            title="Car Care",
            slug="dispatcher-car-care",
        )
        other_service = Service.objects.create(
            category=other_root,
            title="Exterior Car Wash",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        WorkerService.objects.create(worker=related, service=related_service)
        WorkerService.objects.create(worker=multi_category, service=other_service)

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )
        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_all_qualified_workers", paid_at=timezone.now(),
        )

        offers = DispatcherService.dispatch_offers(booking)
        self.assertEqual(
            {offer.worker_id for offer in offers},
            {dedicated.pk, related.pk, multi_category.pk},
        )
        self.assertEqual(len(offers), 3)
        self.assertTrue(all(
            offer.status == WorkerOffer.Status.PENDING for offer in offers
        ))

    def test_dispatcher_never_offers_booking_to_its_own_customer_worker(self):
        """A customer who is also an approved worker must not receive their own job."""
        from apps.bookings.dispatcher import DispatcherService

        self_worker = self._create_eligible_worker(rating=5.0, suffix="77")
        self.customer = self_worker.user
        self.address.user = self.customer
        self.address.save(update_fields=["user"])
        other_worker = self._create_eligible_worker(rating=4.5, suffix="78")

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self._get_booking_time(),
            status=Booking.Status.PENDING,
        )

        from apps.payments.models import Payment
        Payment.objects.create(
            booking=booking, customer=booking.customer,
            stage=Payment.Stage.ADVANCE, amount=Decimal("1.00"),
            status=Payment.Status.PAID, method=Payment.Method.RAZORPAY,
            razorpay_payment_id="test_advance_captured", paid_at=timezone.now(),
        )
        offers = DispatcherService.dispatch_offers(booking)

        self.assertEqual([offer.worker_id for offer in offers], [other_worker.id])
        self.assertFalse(WorkerOffer.objects.filter(
            booking=booking, worker=self_worker
        ).exists())


class PaymentWebhookTest(TestCase):
    """Tests for Razorpay payment webhook."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543700",
            password="password123"
        )
        self.city = City.objects.create(name="Mumbai", state="Maharashtra", booking_enabled=True)
        self.zone = Zone.objects.create(name="Dadar", city=self.city, is_active=True, boundary=Zone.Boundary.RADIUS,
                                        latitude=19.076, longitude=72.8777, coverage_radius_meters=3000)
        self.category = Category.objects.create(title="Cleaning", slug="cleaning-webhook")
        self.service = Service.objects.create(
            category=self.category,
            title="Home Cleaning",
            booking_mode=Service.BookingMode.SCHEDULED,
            pricing_type=Service.PricingType.FIXED,
            is_active=True,
        )
        self.address = Address.objects.create(
            user=self.customer,
            label="home",
            house_details="Floor 2, Apt 301",
            full_address="123 Main Street, Mumbai 400001",
            latitude=19.0760,
            longitude=72.8777,
            zone=self.zone,
        )

    def _make_webhook_payload(self, event_type, order_id, payment_id, amount=50000, currency="INR"):
        """Create a Razorpay webhook payload for testing."""
        return {
            "event": event_type,
            "payload": {
                "payment": {
                    "entity": {
                        "id": payment_id,
                        "order_id": order_id,
                        "amount": amount,
                        "currency": currency,
                        "status": "captured",
                    }
                }
            }
        }

    def _post_webhook(self, payload, secret="whsec_test123"):
        """Post a webhook payload with signature."""
        import hmac
        import hashlib
        import json

        raw_body = json.dumps(payload).encode('utf-8')
        signature = hmac.new(
            secret.encode(),
            raw_body,
            hashlib.sha256,
        ).hexdigest()

        from django.test import Client
        client = Client()
        response = client.post(
            '/api/v1/payments/webhook/',
            data=raw_body,
            content_type='application/json',
            HTTP_X_RAZORPAY_SIGNATURE=signature
        )
        return response

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # Set webhook secret for tests
        from django.conf import settings
        settings.RAZORPAY_WEBHOOK_SECRET = "whsec_test123"

    def test_webhook_payment_captured_success(self):
        """Successful payment.captured webhook marks payment as PAID."""
        from apps.payments.models import Payment
        from django.test import Client

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_test_capture",
        )

        payload = self._make_webhook_payload(
            "payment.captured", "order_test_capture", "pay_test_capture", 50000, "INR"
        )
        response = self._post_webhook(payload)

        self.assertEqual(response.status_code, 200)
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(payment.razorpay_payment_id, "pay_test_capture")

    @patch("razorpay.Client")
    def test_webhook_amount_mismatch_rejected(self, razorpay_client):
        """A captured amount mismatch is automatically refunded, not settled."""
        from apps.payments.models import Payment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_amount_mismatch",
        )

        # Amount in payload is 60000 paise (₹600) but payment is ₹500
        payload = self._make_webhook_payload(
            "payment.captured", "order_amount_mismatch", "pay_amount_mismatch", 60000, "INR"
        )
        gateway = razorpay_client.return_value
        gateway.payment.fetch.return_value = {"amount": 60000, "amount_refunded": 0}
        gateway.payment.refund.return_value = {"id": "rfnd_amount_mismatch"}

        response = self._post_webhook(payload)

        self.assertEqual(response.status_code, 200, response.data)
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.REFUNDED)
        self.assertEqual(payment.razorpay_payment_id, "pay_amount_mismatch")
        gateway.payment.refund.assert_called_once()

    @patch("razorpay.Client")
    def test_webhook_currency_mismatch_rejected(self, razorpay_client):
        """A captured currency mismatch is automatically refunded, not settled."""
        from apps.payments.models import Payment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_currency_mismatch",
        )

        # Currency in payload is USD but payment is INR
        payload = self._make_webhook_payload(
            "payment.captured", "order_currency_mismatch", "pay_currency_mismatch", 50000, "USD"
        )
        gateway = razorpay_client.return_value
        gateway.payment.fetch.return_value = {"amount": 50000, "amount_refunded": 0}
        gateway.payment.refund.return_value = {"id": "rfnd_currency_mismatch"}

        response = self._post_webhook(payload)

        self.assertEqual(response.status_code, 200, response.data)
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.REFUNDED)
        self.assertEqual(payment.razorpay_payment_id, "pay_currency_mismatch")
        gateway.payment.refund.assert_called_once()

    def test_webhook_idempotent_duplicate_captured(self):
        """Duplicate payment.captured events should be idempotent."""
        from apps.payments.models import Payment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_idempotent",
        )

        payload = self._make_webhook_payload(
            "payment.captured", "order_idempotent", "pay_idempotent", 50000, "INR"
        )

        # First call
        response1 = self._post_webhook(payload)
        self.assertEqual(response1.status_code, 200)

        # Second call (duplicate)
        response2 = self._post_webhook(payload)
        self.assertEqual(response2.status_code, 200)

        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)

    def test_webhook_delayed_failed_after_captured(self):
        """Delayed payment.failed after captured should not regress PAID payment."""
        from apps.payments.models import Payment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_delayed_fail",
        )

        # First: captured
        payload_captured = self._make_webhook_payload(
            "payment.captured", "order_delayed_fail", "pay_delayed_fail", 50000, "INR"
        )
        response1 = self._post_webhook(payload_captured)
        self.assertEqual(response1.status_code, 200)

        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)

        # Then: delayed failed event
        payload_failed = self._make_webhook_payload(
            "payment.failed", "order_delayed_fail", "pay_delayed_fail", 50000, "INR"
        )
        response2 = self._post_webhook(payload_failed)
        self.assertEqual(response2.status_code, 200)

        # Payment should remain PAID
        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)

    def test_webhook_authorized_then_captured(self):
        """payment.authorized followed by payment.captured should work."""
        from apps.payments.models import Payment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.ASSIGNED,
        )
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_auth_capture",
        )

        # First: authorized
        payload_auth = self._make_webhook_payload(
            "payment.authorized", "order_auth_capture", "pay_auth_capture", 50000, "INR"
        )
        response1 = self._post_webhook(payload_auth)
        self.assertEqual(response1.status_code, 200)

        payment.refresh_from_db()
        # Authorization is not capture: never mark an order paid until funds
        # are confirmed captured by Razorpay.
        self.assertEqual(payment.status, Payment.Status.PENDING)

        # Then: captured (the event that actually settles the payment)
        payload_capture = self._make_webhook_payload(
            "payment.captured", "order_auth_capture", "pay_auth_capture", 50000, "INR"
        )
        response2 = self._post_webhook(payload_capture)
        self.assertEqual(response2.status_code, 200)

        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)

    def test_webhook_late_capture_after_timeout(self):
        """Q12: Late payment.captured after timeout released worker."""
        from apps.payments.models import Payment
        from django.utils import timezone

        # Create a booking with PENDING status
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timezone.timedelta(days=1),
            status=Booking.Status.PENDING,
        )

        # Create payment that's still PENDING
        payment = Payment.objects.create(
            booking=booking,
            customer=self.customer,
            amount=500,
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_late_webhook",
            created_at=timezone.now() - timezone.timedelta(minutes=10),  # Old enough for timeout
        )

        # First, capture the payment via webhook
        payload = self._make_webhook_payload(
            "payment.captured", "order_late_webhook", "pay_late_webhook", 50000, "INR"
        )
        response = self._post_webhook(payload)
        self.assertEqual(response.status_code, 200)

        payment.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(payment.razorpay_payment_id, "pay_late_webhook")

        booking.refresh_from_db()
        # Booking should be CONFIRMED after payment capture
        self.assertEqual(booking.status, Booking.Status.CONFIRMED)

        # Verify notification was created (Q12 handled)
        notifications = Notification.objects.filter(
            user=self.customer,
            type=Notification.Type.PAYMENT_SUCCESS,
            data__booking_id=booking.id,
        )
        self.assertTrue(notifications.exists())

        # Verify exactly ONE notification was created (no duplicates)
        self.assertEqual(notifications.count(), 1, "Should create exactly one notification to avoid duplicates")

        # Verify Q12-specific notification data
        notification = notifications.first()
        self.assertEqual(notification.data.get("late_webhook"), True)
        self.assertEqual(notification.data.get("booking_id"), booking.id)
        self.assertEqual(notification.data.get("payment_id"), payment.id)


    def test_parent_order_webhook_marks_every_booking_paid_and_confirmed(self):
        from apps.payments.models import Payment

        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timedelta(days=3),
            status=Booking.Status.ASSIGNED,
            pricing_snapshot={"total": "2360.00"},
        )
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_PAYMENT,
            subtotal="2000.00",
            tax_amount="360.00",
            total_amount="2360.00",
        )
        OrderItem.objects.create(
            order=order,
            booking=booking,
            quantity=2,
            line_subtotal="2000.00",
            tax_amount="360.00",
            line_total="2360.00",
        )
        payment = Payment.objects.create(
            order=order,
            customer=self.customer,
            amount="2360.00",
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_parent_checkout",
        )

        payload = self._make_webhook_payload(
            "payment.captured",
            "order_parent_checkout",
            "pay_parent_checkout",
            236000,
            "INR",
        )
        response = self._post_webhook(payload)

        self.assertEqual(response.status_code, 200)
        payment.refresh_from_db()
        order.refresh_from_db()
        booking.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(order.status, Order.Status.PAID)
        self.assertEqual(booking.status, Booking.Status.CONFIRMED)


class CustomerOrderReadIntegrityTest(BookingAPITestMixin, TestCase):
    """Reading an order must never mutate its lifecycle state."""

    def setUp(self):
        self.client = APIClient()
        self.customer = self._create_user("+919876543277")
        self.client.force_authenticate(user=self.customer)
        self.category = Category.objects.create(title="Cleaning", slug="order-read-cleaning")
        self.service = self._create_service(self.category)
        self.address = self._create_address(self.customer)

    def _create_order(self, order_status):
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timedelta(days=2),
            status=Booking.Status.ASSIGNED,
        )
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=order_status,
            total_amount="500.00",
        )
        OrderItem.objects.create(
            order=order,
            booking=booking,
            line_total="500.00",
        )
        return order

    def test_order_detail_does_not_reopen_terminal_order(self):
        order = self._create_order(Order.Status.CANCELLED)
        booking = order.items.get().booking
        booking.status = Booking.Status.CANCELLED
        booking.save(update_fields=["status", "updated_at"])

        response = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["status"], Order.Status.CANCELLED)
        self.assertFalse(response.data["ready_for_payment"])
        self.assertFalse(response.data["items"][0]["can_cancel"])
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.CANCELLED)

    def test_order_detail_does_not_advance_order_status_on_read(self):
        order = self._create_order(Order.Status.AWAITING_ASSIGNMENT)

        response = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["status"], Order.Status.AWAITING_ASSIGNMENT)
        self.assertFalse(response.data["ready_for_payment"])
        self.assertTrue(response.data["items"][0]["can_cancel"])
        self.assertEqual(response.data["items"][0]["booking_id"], order.items.get().booking_id)
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.AWAITING_ASSIGNMENT)

    def test_order_list_does_not_advance_order_status_on_read(self):
        order = self._create_order(Order.Status.AWAITING_ASSIGNMENT)

        response = self.client.get("/api/v1/bookings/orders/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data[0]["status"], Order.Status.AWAITING_ASSIGNMENT)
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.AWAITING_ASSIGNMENT)

    def test_order_detail_reports_customer_rating_state_for_completed_service(self):
        from apps.bookings.models import BookingAssignment
        from apps.ratings.models import BookingRating
        from apps.workers.models import WorkerProfile

        order = self._create_order(Order.Status.AWAITING_ASSIGNMENT)
        booking = order.items.get().booking
        booking.status = Booking.Status.COMPLETED
        booking.save(update_fields=["status", "updated_at"])
        worker_user = self._create_user("+919876543276")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
        )
        BookingAssignment.objects.create(
            booking=booking,
            worker=worker,
            accepted_at=timezone.now() - timedelta(hours=1),
            completed_at=timezone.now(),
        )

        response = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")
        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.data["items"][0]["customer_has_rated"])

        BookingRating.objects.create(
            booking=booking,
            rater=self.customer,
            rated=worker_user,
            rating_type="customer",
            rating=5,
        )
        response = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")
        self.assertTrue(response.data["items"][0]["customer_has_rated"])

    def test_order_detail_shows_active_completion_code_only_to_owning_customer(self):
        order = self._create_order(Order.Status.AWAITING_ASSIGNMENT)
        booking = order.items.get().booking
        booking.status = Booking.Status.IN_PROGRESS
        booking.save(update_fields=["status", "updated_at"])
        expires_at = timezone.now() + timedelta(minutes=10)
        BookingCompletionOTP.objects.create(
            booking=booking,
            code_hash=make_password("0432"),
            expires_at=expires_at,
            last_sent_at=timezone.now(),
        )
        Notification.objects.create(
            user=self.customer,
            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Share your service completion code",
            body="Your AIRway completion code is 0432.",
            channel=Notification.Channel.IN_APP,
            data={
                "booking_id": booking.id,
                "purpose": "service_completion_otp",
                "completion_code": "0432",
                "expires_at": expires_at.isoformat(),
            },
        )

        response = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["items"][0]["completion_otp"]["code"], "0432")

    def test_order_detail_hides_expired_completion_code(self):
        order = self._create_order(Order.Status.AWAITING_ASSIGNMENT)
        booking = order.items.get().booking
        booking.status = Booking.Status.IN_PROGRESS
        booking.save(update_fields=["status", "updated_at"])
        BookingCompletionOTP.objects.create(
            booking=booking,
            code_hash=make_password("0432"),
            expires_at=timezone.now() - timedelta(minutes=1),
            last_sent_at=timezone.now() - timedelta(minutes=11),
        )
        Notification.objects.create(
            user=self.customer,
            type=Notification.Type.SYSTEM_ANNOUNCEMENT,
            title="Share your service completion code",
            body="Your AIRway completion code is 0432.",
            channel=Notification.Channel.IN_APP,
            data={
                "booking_id": booking.id,
                "purpose": "service_completion_otp",
                "completion_code": "0432",
            },
        )

        response = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")

        self.assertEqual(response.status_code, 200)
        self.assertIsNone(response.data["items"][0]["completion_otp"])


class MultiServiceCheckoutAPITest(BookingAPITestMixin, TestCase):
    def setUp(self):
        self.client = APIClient()
        self.customer = self._create_user("+919876543288")
        self.client.force_authenticate(user=self.customer)
        self.category = Category.objects.create(title="Cleaning", slug="checkout-cleaning")
        self.service = self._create_service(self.category, title="Deep Home Cleaning")
        self.variant = self._create_variant(self.service, price=1000, mrp=1200)
        self.address = self._create_address(self.customer)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=self.service,
            defaults={"is_active": True},
        )
        self.cart = CustomerCart.objects.create(customer=self.customer, address=self.address)
        self.cart_item = CartItem.objects.create(
            cart=self.cart,
            service=self.service,
            variant=self.variant,
            quantity=2,
            pricing_snapshot={"line_total": "2000.00"},
        )

    def test_checkout_dispatches_offer_to_eligible_worker(self):
        worker_user = self._create_user("+919876543299")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
            is_online=True,
        )
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=self.address.zone)
        scheduled_at = visit_at_eleven()
        local_scheduled_at = timezone.localtime(scheduled_at)
        WorkerSchedule.objects.create(
            worker=worker,
            weekday=local_scheduled_at.weekday(),
            is_active=True,
            start_time=time(0, 0),
            end_time=time(23, 59),
        )

        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "items": [{
                    "cart_item_id": self.cart_item.id,
                    "scheduled_at": scheduled_at.isoformat(),
                }]
            },
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        booking_id = response.data["items"][0]["booking_id"]
        self.assertEqual(
            WorkerOffer.objects.filter(booking_id=booking_id, worker=worker).count(),
            0,
        )
        self.assertTrue(response.data["dispatch"]["deferred_until_advance_payment"])
        self.assertEqual(response.data["next_step"].split(".")[0], "Pay the 30% advance to start worker matching")

    def test_advance_payment_is_blocked_when_no_worker_can_cover_the_slot(self):
        cover_services(self.service)
        from apps.payments.models import Payment

        scheduled_at = (visit_at_eleven()).isoformat()
        checkout = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [{"cart_item_id": self.cart_item.id, "scheduled_at": scheduled_at}]},
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)

        # Coverage disappears after checkout, before collecting the advance.
        WorkerSchedule.objects.update(is_active=False)
        payment = self.client.post(
            "/api/v1/payments/create-order/",
            {"order_id": checkout.data["order_id"], "stage": "advance"},
            format="json",
        )

        self.assertEqual(payment.status_code, 400, payment.data)
        self.assertIn("No professional can cover this entire appointment within 20 km", payment.data["detail"])
        self.assertFalse(Payment.objects.filter(
            order_id=checkout.data["order_id"],
            stage=Payment.Stage.ADVANCE,
        ).exists())

    def test_checkout_creates_one_parent_order_and_booking_line(self):
        cover_services(self.service)
        scheduled_at = (visit_at_eleven()).isoformat()
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "items": [
                    {
                        "cart_item_id": self.cart_item.id,
                        "scheduled_at": scheduled_at,
                    }
                ]
            },
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"], customer=self.customer)
        self.assertEqual(order.items.count(), 1)
        order_item = order.items.select_related("booking").get()
        self.assertEqual(order_item.quantity, 2)
        self.assertEqual(order_item.booking.service, self.service)
        self.assertEqual(order_item.booking.address, self.address)
        self.assertEqual(order.status, Order.Status.AWAITING_ASSIGNMENT)
        self.assertFalse(self.cart.items.exists())

    def test_checkout_creates_recurring_wash_plan_from_customer_answers(self):
        category = Category.objects.create(
            title="Monthly Car Wash Plans",
            slug="monthly-car-wash-plans",
        )
        service = self._create_service(category, title="Monthly Car Wash Plan")
        cover_services(self.service, service)
        service.booking_mode = Service.BookingMode.INSPECTION
        service.pricing_type = Service.PricingType.QUOTE
        service.visit_fee = Decimal("100.00")
        service.duration_minutes = 30
        service.save(update_fields=[
            "booking_mode", "pricing_type", "visit_fee",
            "duration_minutes", "updated_at",
        ])
        answers = {
            "vehicle_type": "SUV",
            "vehicle_quantity": 2,
            "wash_frequency": "Twice a week",
            "subscription_duration": "3 months",
        }
        field_specs = [
            ("vehicle_type", "Vehicle type", FormField.FieldType.SELECT, ["SUV"], True),
            ("vehicle_quantity", "Number of vehicles", FormField.FieldType.NUMBER, [], True),
            ("wash_frequency", "Preferred wash frequency", FormField.FieldType.SELECT, ["Daily", "Alternate day", "Twice a week", "Weekly", "Fortnightly"], True),
            ("subscription_duration", "Plan duration", FormField.FieldType.SELECT, ["15 days", "1 month", "3 months", "6 months"], True),
        ]
        for key, label, field_type, options, required in field_specs:
            FormField.objects.create(
                service=service, key=key, label=label, field_type=field_type,
                options=options, is_required=required, is_active=True,
            )
        self.cart_item.delete()
        cart_item = CartItem.objects.create(
            cart=self.cart, service=service, form_answers=answers,
            pricing_snapshot={"line_total": "118.00"},
        )

        first_visit = visit_at_eleven()
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [{
                "cart_item_id": cart_item.id,
                "scheduled_at": first_visit.isoformat(),
            }]},
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        plan = RecurringWashPlan.objects.get(order_id=response.data["order_id"])
        self.assertEqual(plan.source_booking_id, response.data["items"][0]["booking_id"])
        self.assertEqual(plan.frequency, RecurringWashPlan.Frequency.TWICE_WEEKLY)
        self.assertEqual(plan.duration_days, 90)
        self.assertEqual(plan.vehicle_type, "SUV")
        self.assertEqual(plan.vehicle_quantity, 2)
        self.assertEqual(plan.starts_on, timezone.localtime(first_visit).date())
        self.assertEqual(plan.status, RecurringWashPlan.Status.AWAITING_QUOTE)
        self.assertEqual(plan.ends_on - plan.starts_on, timedelta(days=89))

    def test_checkout_requires_schedule_for_every_cart_item(self):
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": []},
            format="json",
        )
        self.assertEqual(response.status_code, 400)
        self.assertTrue(self.cart.items.exists())

    def test_checkout_rejects_duplicate_cart_item_ids(self):
        cover_services(self.service)
        scheduled_at = (visit_at_eleven()).isoformat()
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "items": [
                    {"cart_item_id": self.cart_item.id, "scheduled_at": scheduled_at},
                    {"cart_item_id": self.cart_item.id, "scheduled_at": scheduled_at},
                ]
            },
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn("Duplicate cart_item_id", response.data["detail"])
        self.assertTrue(self.cart.items.filter(pk=self.cart_item.id).exists())
        self.assertFalse(Order.objects.filter(customer=self.customer).exists())

    def test_checkout_reprices_addon_quantities_on_server(self):
        cover_services(self.service)
        addon = AddOn.objects.create(
            service=self.service,
            title="Extra room",
            mrp=150,
            price=100,
        )
        self.cart_item.addon_selections = [{"id": addon.id, "quantity": 3}]
        self.cart_item.save(update_fields=["addon_selections", "updated_at"])

        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "items": [{
                    "cart_item_id": self.cart_item.id,
                    "scheduled_at": (visit_at_eleven()).isoformat(),
                }]
            },
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"])
        order_item = order.items.select_related("booking").get()
        # (variant 1000 + 3 x addon 100) x quantity 2, plus 18% GST.
        self.assertEqual(order_item.line_subtotal, Decimal("2600.00"))
        self.assertEqual(order_item.tax_amount, Decimal("468.00"))
        self.assertEqual(order_item.line_total, Decimal("3068.00"))
        booking_addon = order_item.booking.booking_addons.get(addon=addon)
        self.assertEqual(booking_addon.quantity, 3)
        self.assertEqual(booking_addon.total_price, Decimal("300.00"))

    def test_checkout_charges_inspection_visit_fee_once_for_multiple_units(self):
        cover_services(self.service)
        self.service.booking_mode = Service.BookingMode.INSPECTION
        self.service.visit_fee = Decimal("125.00")
        self.service.save(update_fields=["booking_mode", "visit_fee", "updated_at"])
        addon = AddOn.objects.create(
            service=self.service,
            title="Extra room",
            mrp=150,
            price=100,
        )
        self.cart_item.addon_selections = [{"id": addon.id, "quantity": 3}]
        self.cart_item.save(update_fields=["addon_selections", "updated_at"])

        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [{
                "cart_item_id": self.cart_item.id,
                "scheduled_at": (visit_at_eleven()).isoformat(),
            }]},
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        order_item = OrderItem.objects.get(order_id=response.data["order_id"])
        # (₹1,000 package + 3 x ₹100 add-on) x 2 units + one ₹125 visit fee.
        self.assertEqual(order_item.line_subtotal, Decimal("2725.00"))
        self.assertEqual(order_item.tax_amount, Decimal("490.50"))
        self.assertEqual(order_item.line_total, Decimal("3215.50"))

    def test_parent_order_booking_line_cannot_be_confirmed_independently(self):
        cover_services(self.service)
        scheduled_at = (visit_at_eleven()).isoformat()
        checkout = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [{"cart_item_id": self.cart_item.id, "scheduled_at": scheduled_at}]},
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)
        booking_id = checkout.data["items"][0]["booking_id"]

        response = self.client.post(
            f"/api/v1/bookings/{booking_id}/confirm/",
            {},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn("parent order", response.data["detail"].lower())
        self.assertFalse(WorkerOffer.objects.filter(booking_id=booking_id, order__isnull=True).exists())

    def test_checkout_allows_same_time_services_in_one_order(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        cover_services(self.service, second_service)
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )
        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        same_time = (visit_at_eleven()).isoformat()
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [
                {"cart_item_id": self.cart_item.id, "scheduled_at": same_time},
                {"cart_item_id": second_item.id, "scheduled_at": same_time},
            ]},
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"])
        self.assertEqual(order.items.count(), 2)
        self.assertEqual(
            set(order.items.values_list("booking__scheduled_at", flat=True)),
            {order.items.first().booking.scheduled_at},
        )

    def test_shared_appointment_mode_persists_common_schedule(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        cover_services(self.service, second_service)
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )
        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        shared_time = (visit_at_eleven()).isoformat()
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "schedule_mode": "same_appointment",
                "items": [
                    {"cart_item_id": self.cart_item.id, "scheduled_at": shared_time},
                    {"cart_item_id": second_item.id, "scheduled_at": shared_time},
                ],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"])
        self.assertEqual(order.metadata["scheduling_v1"]["mode"], "same_appointment")
        self.assertIsNotNone(order.metadata["scheduling_v1"]["shared_appointment_at"])
        self.assertEqual(
            order.items.values_list("booking__scheduled_at", flat=True).distinct().count(),
            1,
        )
        group = order.appointment_groups.get()
        self.assertEqual(group.bookings.count(), 2)
        self.assertEqual(group.scheduled_at, order.items.first().booking.scheduled_at)

    def test_shared_appointment_dispatches_and_assigns_one_worker_for_every_service(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )
        worker_user = self._create_user("+919876543285")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user, status=WorkerProfile.Status.APPROVED, commission_rate=Decimal("20.00"), is_online=True
        )
        WorkerZone.objects.create(worker=worker, zone=self.address.zone)
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerService.objects.create(worker=worker, service=second_service)
        for weekday in range(7):
            WorkerSchedule.objects.create(
                worker=worker, weekday=weekday, is_active=True,
                start_time=time(0, 0), end_time=time(23, 59),
            )

        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        same_time = timezone.make_aware(
            datetime.combine(timezone.localdate() + timedelta(days=2), time(12, 0))
        )
        checkout = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "schedule_mode": "same_appointment",
                "group_message": "Please call once you arrive.",
                "items": [
                    {"cart_item_id": self.cart_item.id, "scheduled_at": same_time.isoformat()},
                    {"cart_item_id": second_item.id, "scheduled_at": same_time.isoformat()},
                ],
            },
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)
        order = Order.objects.get(pk=checkout.data["order_id"])
        group = order.appointment_groups.get()
        self.assertEqual(group.bookings.count(), 2)
        self.assertEqual(group.customer_message, "Please call once you arrive.")

        from apps.payments.models import Payment
        Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal(order.metadata["payment_allocation_v1"]["advance_total"]),
            method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
        )
        from apps.bookings.dispatcher import DispatcherService
        DispatcherService.dispatch_order(order)

        group_offers = WorkerOffer.objects.filter(appointment_group=group)
        self.assertEqual(group_offers.count(), 1)
        offer = group_offers.get()
        self.assertEqual(offer.worker_id, worker.pk)
        self.assertFalse(
            WorkerOffer.objects.filter(
                booking__appointment_group=group,
                appointment_group__isnull=True,
                status=WorkerOffer.Status.PENDING,
            ).exists()
        )

        worker_client = APIClient()
        worker_client.force_authenticate(user=worker_user)
        accepted = worker_client.post(
            f"/api/v1/workers/offers/{offer.pk}/accept/", {}, format="json"
        )
        self.assertEqual(accepted.status_code, 200, accepted.data)
        assignments = BookingAssignment.objects.filter(booking__appointment_group=group)
        self.assertEqual(assignments.count(), 2)
        self.assertEqual(set(assignments.values_list("worker_id", flat=True)), {worker.pk})
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.AWAITING_PAYMENT)

        first_assignment = assignments.order_by("pk").first()
        started = self._start_job_with_arrival_otp(
            worker_client, first_assignment.booking_id, self.customer
        )
        self.assertEqual(started.status_code, 200, started.data)
        self.assertEqual(
            set(group.bookings.values_list("status", flat=True)),
            {Booking.Status.IN_PROGRESS},
        )

    def test_group_dispatch_offers_to_all_eligible_workers_and_first_acceptance_wins(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )

        child_category = Category.objects.create(
            parent=self.category,
            title="Window Cleaning",
            slug="group-priority-window-cleaning",
        )
        related_service = self._create_service(child_category, title="Window Cleaning")
        other_root = Category.objects.create(
            title="Car Care",
            slug="group-priority-car-care",
        )
        multi_category_service = self._create_service(
            other_root, title="Exterior Car Wash"
        )

        workers = []
        for suffix, rating in (("286", 3.0), ("287", 5.0), ("288", 4.5)):
            user = self._create_user(f"+919876549{suffix}")
            worker = WorkerProfile.objects.create(
                latitude=19.0760, longitude=72.8777,
                user=user, status=WorkerProfile.Status.APPROVED,
                commission_rate=Decimal("20.00"),
                is_online=True, rating_avg=rating,
            )
            WorkerZone.objects.create(worker=worker, zone=self.address.zone)
            WorkerService.objects.create(worker=worker, service=self.service)
            WorkerService.objects.create(worker=worker, service=second_service)
            for weekday in range(7):
                WorkerSchedule.objects.create(
                    worker=worker, weekday=weekday, is_active=True,
                    start_time=time(0, 0), end_time=time(23, 59),
                )
            workers.append(worker)

        WorkerService.objects.create(worker=workers[1], service=related_service)
        WorkerService.objects.create(worker=workers[2], service=multi_category_service)

        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        same_time = timezone.make_aware(
            datetime.combine(timezone.localdate() + timedelta(days=2), time(12, 0))
        )
        checkout = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "schedule_mode": "same_appointment",
                "items": [
                    {"cart_item_id": self.cart_item.id, "scheduled_at": same_time.isoformat()},
                    {"cart_item_id": second_item.id, "scheduled_at": same_time.isoformat()},
                ],
            },
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)
        order = Order.objects.get(pk=checkout.data["order_id"])
        group = order.appointment_groups.get()
        from apps.payments.models import Payment
        Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal(order.metadata["payment_allocation_v1"]["advance_total"]),
            method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
        )

        from apps.bookings.dispatcher import DispatcherService
        DispatcherService.dispatch_order(order)
        offers = list(group.worker_offers.filter(
            status=WorkerOffer.Status.PENDING
        ).order_by("worker_id"))
        self.assertEqual(
            {offer.worker_id for offer in offers},
            {worker.pk for worker in workers},
        )

        # Every eligible worker receives the request at the same time.
        # The first valid acceptance wins and closes the other offers.
        winning_offer = next(offer for offer in offers if offer.worker_id == workers[0].pk)
        worker_client = APIClient()
        worker_client.force_authenticate(user=workers[0].user)
        accepted = worker_client.post(
            f"/api/v1/workers/offers/{winning_offer.pk}/accept/", {}, format="json"
        )
        self.assertEqual(accepted.status_code, 200, accepted.data)

        winning_offer.refresh_from_db()
        self.assertEqual(winning_offer.status, WorkerOffer.Status.ACCEPTED)
        self.assertFalse(group.worker_offers.filter(status=WorkerOffer.Status.PENDING).exists())
        self.assertEqual(
            set(BookingAssignment.objects.filter(
                booking__appointment_group=group
            ).values_list("worker_id", flat=True)),
            {workers[0].pk},
        )

    def test_cancelling_one_appointment_group_does_not_cancel_other_groups(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        cover_services(self.service, second_service)
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )
        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        first_time = visit_at_eleven()
        second_time = visit_at_eleven(3)
        checkout = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "schedule_mode": "separate",
                "items": [
                    {"cart_item_id": self.cart_item.id, "scheduled_at": first_time.isoformat()},
                    {"cart_item_id": second_item.id, "scheduled_at": second_time.isoformat()},
                ],
            },
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)
        order = Order.objects.get(pk=checkout.data["order_id"])
        groups = list(order.appointment_groups.order_by("group_number"))
        self.assertEqual(len(groups), 2)

        cancelled = self.client.post(
            f"/api/v1/bookings/appointment-groups/{groups[0].pk}/cancel/",
            {},
            format="json",
        )
        self.assertEqual(cancelled.status_code, 200, cancelled.data)
        self.assertEqual(
            groups[0].bookings.get().status,
            Booking.Status.CANCELLED,
        )
        self.assertEqual(
            groups[1].bookings.get().status,
            Booking.Status.PENDING,
        )
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.PARTIALLY_CANCELLED)

    def test_shared_appointment_rejects_different_service_times_atomically(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        cover_services(self.service, second_service)
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )
        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        first_time = visit_at_eleven()
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "schedule_mode": "same_appointment",
                "items": [
                    {"cart_item_id": self.cart_item.id, "scheduled_at": first_time.isoformat()},
                    {
                        "cart_item_id": second_item.id,
                        "scheduled_at": (first_time + timedelta(hours=1)).isoformat(),
                    },
                ],
            },
            format="json",
        )
        self.assertEqual(response.status_code, 400, response.data)
        self.assertIn("same date and time", response.data["detail"].lower())
        self.assertTrue(self.cart.items.filter(pk=self.cart_item.id).exists())
        self.assertTrue(self.cart.items.filter(pk=second_item.id).exists())
        self.assertFalse(Order.objects.filter(customer=self.customer).exists())
        self.assertFalse(Booking.objects.filter(customer=self.customer).exists())

    def test_multi_service_order_dispatches_each_line_to_its_own_eligible_workers(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        workers = []
        for phone, service in (("+919876543281", self.service), ("+919876543282", second_service)):
            user = self._create_user(phone)
            worker = WorkerProfile.objects.create(
                latitude=19.0760, longitude=72.8777,
                user=user, status=WorkerProfile.Status.APPROVED, commission_rate=Decimal("20.00"), is_online=True
            )
            WorkerZone.objects.create(worker=worker, zone=self.address.zone)
            WorkerService.objects.create(worker=worker, service=service)
            for weekday in range(7):
                WorkerSchedule.objects.create(
                    worker=worker, weekday=weekday, is_active=True,
                    start_time=time(0, 0), end_time=time(23, 59),
                )
            workers.append(worker)
        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        same_time = timezone.make_aware(
            datetime.combine(timezone.localdate() + timedelta(days=2), time(12, 0))
        )
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [
                {"cart_item_id": self.cart_item.id, "scheduled_at": same_time.isoformat()},
                {"cart_item_id": second_item.id, "scheduled_at": same_time.isoformat()},
            ]},
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"])
        from apps.payments.models import Payment
        Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal(order.metadata["payment_allocation_v1"]["advance_total"]),
            method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
        )
        from apps.bookings.dispatcher import DispatcherService
        DispatcherService.dispatch_order(order)
        booking_ids = list(order.items.values_list("booking_id", flat=True))
        self.assertEqual(WorkerOffer.objects.filter(order__isnull=True, booking_id__in=booking_ids).count(), 2)
        self.assertEqual(
            set(WorkerOffer.objects.filter(booking_id=booking_ids[0]).values_list("worker_id", flat=True)),
            {workers[0].pk},
        )
        self.assertEqual(
            set(WorkerOffer.objects.filter(booking_id=booking_ids[1]).values_list("worker_id", flat=True)),
            {workers[1].pk},
        )

    def test_different_workers_can_accept_different_lines_of_one_order(self):
        second_service = self._create_service(self.category, title="Bathroom Cleaning")
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        workers = []
        for phone, service in (("+919876543283", self.service), ("+919876543284", second_service)):
            user = self._create_user(phone)
            worker = WorkerProfile.objects.create(
                latitude=19.0760, longitude=72.8777,
                user=user, status=WorkerProfile.Status.APPROVED, commission_rate=Decimal("20.00"), is_online=True
            )
            WorkerZone.objects.create(worker=worker, zone=self.address.zone)
            WorkerService.objects.create(worker=worker, service=service)
            for weekday in range(7):
                WorkerSchedule.objects.create(
                    worker=worker, weekday=weekday, is_active=True,
                    start_time=time(0, 0), end_time=time(23, 59),
                )
            workers.append((user, worker))
        second_item = CartItem.objects.create(
            cart=self.cart, service=second_service, variant=second_variant,
            quantity=1, pricing_snapshot={"line_total": "500.00"},
        )
        same_time = timezone.make_aware(
            datetime.combine(timezone.localdate() + timedelta(days=2), time(12, 0))
        )
        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [
                {"cart_item_id": self.cart_item.id, "scheduled_at": same_time.isoformat()},
                {"cart_item_id": second_item.id, "scheduled_at": same_time.isoformat()},
            ]},
            format="json",
        )
        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"])
        from apps.payments.models import Payment
        Payment.objects.create(
            order=order, customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal(order.metadata["payment_allocation_v1"]["advance_total"]),
            method=Payment.Method.RAZORPAY, status=Payment.Status.PAID,
        )
        from apps.bookings.dispatcher import DispatcherService
        DispatcherService.dispatch_order(order)
        for booking_id, (user, worker) in zip(
            order.items.order_by("created_at").values_list("booking_id", flat=True), workers
        ):
            offer = WorkerOffer.objects.get(booking_id=booking_id, worker=worker, order__isnull=True)
            worker_client = APIClient()
            worker_client.force_authenticate(user=user)
            accepted = worker_client.post(
                f"/api/v1/workers/offers/{offer.pk}/accept/", {}, format="json"
            )
            self.assertEqual(accepted.status_code, 200, accepted.data)
        assignments = BookingAssignment.objects.filter(booking__order_item__order=order)
        self.assertEqual(assignments.count(), 2)
        self.assertEqual(
            set(assignments.values_list("worker_id", flat=True)),
            {worker.pk for _, worker in workers},
        )
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.AWAITING_PAYMENT)

    def test_checkout_creates_multiple_service_lines_in_one_order(self):
        second_service = self._create_service(
            self.category,
            title="Bathroom Cleaning",
        )
        cover_services(self.service, second_service)
        second_variant = self._create_variant(second_service, price=500, mrp=600)
        CityService.objects.update_or_create(
            city=self.address.zone.city,
            service=second_service,
            defaults={"is_active": True},
        )
        second_item = CartItem.objects.create(
            cart=self.cart,
            service=second_service,
            variant=second_variant,
            quantity=1,
            pricing_snapshot={"line_total": "500.00"},
        )

        response = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {
                "items": [
                    {
                        "cart_item_id": self.cart_item.id,
                        "scheduled_at": (visit_at_eleven()).isoformat(),
                    },
                    {
                        "cart_item_id": second_item.id,
                        "scheduled_at": (visit_at_eleven(3)).isoformat(),
                    },
                ]
            },
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        order = Order.objects.get(pk=response.data["order_id"])
        self.assertEqual(order.items.count(), 2)
        self.assertEqual(
            set(order.items.values_list("booking__service_id", flat=True)),
            {self.service.id, second_service.id},
        )
        self.assertFalse(self.cart.items.exists())

    @override_settings(PRIVATE_UPLOAD_ROOT="/tmp/airway-test-private-uploads")
    def test_cart_schedule_and_mode_are_persisted(self):
        cover_services(self.service)
        scheduled_at = (visit_at_eleven()).isoformat()
        schedule_data = {"scheduled_at": scheduled_at}

        item_response = self.client.patch(
            f"/api/v1/bookings/cart/items/{self.cart_item.pk}/",
            {"schedule_data": schedule_data},
            format="json",
        )
        self.assertEqual(item_response.status_code, 200, item_response.data)
        self.cart_item.refresh_from_db()
        self.assertEqual(
            self.cart_item.schedule_data["scheduled_at"],
            scheduled_at,
        )

        mode_response = self.client.patch(
            "/api/v1/bookings/cart/",
            {"schedule_mode": "same_appointment"},
            format="json",
        )
        self.assertEqual(mode_response.status_code, 200, mode_response.data)
        self.cart.refresh_from_db()
        self.assertEqual(self.cart.schedule_mode, "same_appointment")

        cart_response = self.client.get("/api/v1/bookings/cart/")
        self.assertEqual(cart_response.status_code, 200, cart_response.data)
        self.assertEqual(cart_response.data["schedule_mode"], "same_appointment")
        self.assertEqual(
            cart_response.data["items"][0]["schedule_data"]["scheduled_at"],
            scheduled_at,
        )


class PartialCancellationBalanceSettlementTest(BookingAPITestMixin, TestCase):
    """The final balance is due only for completed, non-cancelled order lines."""

    def setUp(self):
        self.customer = self._create_user("+919876543299")
        self.category = self._create_category(
            title="Balance settlement", slug="balance-settlement"
        )
        self.service = self._create_service(self.category)
        self.address = self._create_address(self.customer)

    def test_balance_capture_succeeds_when_other_order_line_was_cancelled(self):
        from apps.payments.models import Payment
        from apps.payments.verify_view import _process_verified_payment

        completed_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timedelta(days=1),
            status=Booking.Status.COMPLETED,
        )
        BookingCompletionOTP.objects.create(
            booking=completed_booking, code_hash="unused", last_sent_at=timezone.now(),
            expires_at=timezone.now() + timedelta(minutes=5), verified_at=timezone.now(),
        )
        cancelled_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timedelta(days=2),
            status=Booking.Status.CANCELLED,
        )
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.PARTIALLY_CANCELLED,
            total_amount=Decimal("200.00"),
            metadata={
                "payment_allocation_v1": {
                    "percentage": "30",
                    "advance_total": "60.00",
                    "balance_total": "140.00",
                    "advance": [
                        {"order_item_id": 1, "amount": "30.00"},
                        {"order_item_id": 2, "amount": "30.00"},
                    ],
                    "balance": [
                        {"order_item_id": 1, "amount": "70.00"},
                        {"order_item_id": 2, "amount": "70.00"},
                    ],
                }
            },
        )
        completed_item = OrderItem.objects.create(
            order=order, booking=completed_booking, quantity=1,
            line_total=Decimal("100.00"),
        )
        cancelled_item = OrderItem.objects.create(
            order=order, booking=cancelled_booking, quantity=1,
            line_total=Decimal("100.00"),
        )
        order.metadata["payment_allocation_v1"]["advance"] = [
            {"order_item_id": completed_item.pk, "amount": "30.00"},
            {"order_item_id": cancelled_item.pk, "amount": "30.00"},
        ]
        order.metadata["payment_allocation_v1"]["balance"] = [
            {"order_item_id": completed_item.pk, "amount": "70.00"},
            {"order_item_id": cancelled_item.pk, "amount": "70.00"},
        ]
        order.save(update_fields=["metadata", "updated_at"])

        Payment.objects.create(
            order=order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("70.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
            razorpay_order_id="order_partial_cancel_balance",
        )

        payment = Payment.objects.get(order=order, stage=Payment.Stage.BALANCE)
        response = _process_verified_payment(
            payment=payment,
            razorpay_payment_id="pay_partial_cancel_balance",
            razorpay_order_id="order_partial_cancel_balance",
            customer=self.customer,
            source="test",
        )

        self.assertEqual(response.status_code, 200, response.data)
        payment.refresh_from_db()
        order.refresh_from_db()
        self.assertEqual(payment.status, Payment.Status.PAID)
        self.assertEqual(payment.razorpay_payment_id, "pay_partial_cancel_balance")
        self.assertEqual(order.status, Order.Status.PARTIALLY_CANCELLED)
        self.assertEqual(completed_item.booking.status, Booking.Status.COMPLETED)
        self.assertEqual(cancelled_item.booking.status, Booking.Status.CANCELLED)




class GroupedOrderCancellationIntegrityTest(BookingAPITestMixin, TestCase):
    """Cancelling one child service must not disturb the other order lines."""

    def setUp(self):
        from datetime import timedelta
        from apps.payments.models import Payment
        from apps.workers.models import WorkerProfile

        self.customer = self._create_user("+919876543277")
        self.client = APIClient()
        self.client.force_authenticate(user=self.customer)
        self.category = Category.objects.create(
            title="Grouped cancellation", slug="grouped-cancellation"
        )
        self.service = self._create_service(self.category, title="Exterior Wash")
        self.second_service = self._create_service(
            self.category, title="Interior Cleaning"
        )
        self.address = self._create_address(self.customer)
        self.worker_user = self._create_user("+919876543278")
        self.worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
            is_online=True,
        )
        self.first = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timedelta(days=1),
            status=Booking.Status.ASSIGNED,
            pricing_snapshot={"total": "100.00"},
        )
        self.second = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.second_service,
            scheduled_at=timezone.now() + timedelta(days=1, hours=2),
            status=Booking.Status.PENDING,
            pricing_snapshot={"total": "100.00"},
        )
        self.order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            total_amount=Decimal("200.00"),
            metadata={
                "payment_allocation_v1": {
                    "percentage": "30",
                    "advance_total": "60.00",
                    "balance_total": "140.00",
                    "advance": [],
                    "balance": [],
                }
            },
        )
        self.first_item = OrderItem.objects.create(
            order=self.order, booking=self.first, line_total=Decimal("100.00")
        )
        self.second_item = OrderItem.objects.create(
            order=self.order, booking=self.second, line_total=Decimal("100.00")
        )
        self.order.metadata["payment_allocation_v1"]["advance"] = [
            {"order_item_id": self.first_item.pk, "booking_id": self.first.pk, "amount": "30.00"},
            {"order_item_id": self.second_item.pk, "booking_id": self.second.pk, "amount": "30.00"},
        ]
        self.order.metadata["payment_allocation_v1"]["balance"] = [
            {"order_item_id": self.first_item.pk, "booking_id": self.first.pk, "amount": "70.00"},
            {"order_item_id": self.second_item.pk, "booking_id": self.second.pk, "amount": "70.00"},
        ]
        self.order.save(update_fields=["metadata", "updated_at"])
        Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal("60.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            razorpay_payment_id="test_grouped_cancellation_advance",
        )
        BookingAssignment.objects.create(
            booking=self.first, worker=self.worker, accepted_at=timezone.now()
        )
        expiry = timezone.now() + timedelta(minutes=10)
        self.first_offer = WorkerOffer.objects.create(
            booking=self.first,
            worker=self.worker,
            status=WorkerOffer.Status.ACCEPTED,
            expires_at=expiry,
            accepted_at=timezone.now(),
            responded_at=timezone.now(),
        )
        self.second_offer = WorkerOffer.objects.create(
            booking=self.second,
            worker=self.worker,
            status=WorkerOffer.Status.PENDING,
            expires_at=expiry,
        )

    def test_cancelling_assigned_order_line_preserves_other_service_offer(self):
        response = self.client.post(
            f"/api/v1/bookings/{self.first.pk}/cancel/",
            {"reason": "Customer cancelled exterior wash"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)

        self.first.refresh_from_db()
        self.second.refresh_from_db()
        self.order.refresh_from_db()
        self.first_offer.refresh_from_db()
        self.second_offer.refresh_from_db()

        self.assertEqual(self.first.status, Booking.Status.CANCELLED)
        self.assertFalse(BookingAssignment.objects.filter(booking=self.first).exists())
        self.assertEqual(self.first_offer.status, WorkerOffer.Status.WITHDRAWN)
        self.assertEqual(self.second.status, Booking.Status.PENDING)
        self.assertEqual(self.second_offer.status, WorkerOffer.Status.PENDING)
        self.assertEqual(self.order.status, Order.Status.PARTIALLY_CANCELLED)
        self.assertEqual(
            WorkerOffer.objects.filter(
                booking=self.second,
                status__in=(WorkerOffer.Status.PENDING, WorkerOffer.Status.ACCEPTED),
            ).count(),
            1,
        )


    def test_cancelling_every_service_marks_grouped_order_cancelled(self):
        first_response = self.client.post(
            f"/api/v1/bookings/{self.first.pk}/cancel/",
            {"reason": "Cancel first service"},
            format="json",
        )
        self.assertEqual(first_response.status_code, 200, first_response.data)

        second_response = self.client.post(
            f"/api/v1/bookings/{self.second.pk}/cancel/",
            {"reason": "Cancel remaining service"},
            format="json",
        )
        self.assertEqual(second_response.status_code, 200, second_response.data)

        self.first.refresh_from_db()
        self.second.refresh_from_db()
        self.order.refresh_from_db()
        self.first_offer.refresh_from_db()
        self.second_offer.refresh_from_db()

        self.assertEqual(self.first.status, Booking.Status.CANCELLED)
        self.assertEqual(self.second.status, Booking.Status.CANCELLED)
        self.assertEqual(self.order.status, Order.Status.CANCELLED)
        self.assertEqual(self.first_offer.status, WorkerOffer.Status.WITHDRAWN)
        self.assertEqual(self.second_offer.status, WorkerOffer.Status.WITHDRAWN)
        self.assertFalse(BookingAssignment.objects.filter(
            booking__in=(self.first, self.second)
        ).exists())


class ServiceRefundLifecycleTest(BookingAPITestMixin, TestCase):
    """Cancellation refunds must follow immutable per-service payment splits."""

    def setUp(self):
        from decimal import Decimal
        from apps.payments.models import Payment
        from apps.wallet.models import Wallet

        self.customer = self._create_user("+919876543299")
        self.client = APIClient()
        self.client.force_authenticate(user=self.customer)
        self.address = self._create_address(self.customer)
        category = self._create_category("Refunds", "refund-lifecycle")
        service = self._create_service(category, "Refundable Service")
        self.cancelled_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=service,
            scheduled_at=timezone.now() + timedelta(days=1),
            status=Booking.Status.CANCELLED,
            pricing_snapshot={"total": "100.00"},
        )
        self.active_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=service,
            scheduled_at=timezone.now() + timedelta(days=2),
            status=Booking.Status.PENDING,
            pricing_snapshot={"total": "100.00"},
        )
        self.order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.PARTIALLY_CANCELLED,
            total_amount=Decimal("200.00"),
        )
        self.cancelled_item = OrderItem.objects.create(
            order=self.order, booking=self.cancelled_booking,
            line_total=Decimal("100.00"),
        )
        self.active_item = OrderItem.objects.create(
            order=self.order, booking=self.active_booking,
            line_total=Decimal("100.00"),
        )
        self.payment = Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.ADVANCE,
            amount=Decimal("140.00"),
            wallet_amount=Decimal("60.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            razorpay_order_id="order_refund_lifecycle",
            razorpay_payment_id="pay_refund_lifecycle",
            raw_response={
                "service_allocation_v1": [
                    {
                        "order_item_id": self.cancelled_item.id,
                        "booking_id": self.cancelled_booking.id,
                        "total": "100.00",
                        "wallet_amount": "30.00",
                        "gateway_amount": "70.00",
                    },
                    {
                        "order_item_id": self.active_item.id,
                        "booking_id": self.active_booking.id,
                        "total": "100.00",
                        "wallet_amount": "30.00",
                        "gateway_amount": "70.00",
                    },
                ]
            },
        )
        self.wallet, _ = Wallet.objects.get_or_create(user=self.customer)

    @patch("apps.payments.refunds.razorpay.Client")
    def test_partial_service_refund_uses_only_its_wallet_and_gateway_shares(self, gateway_client):
        from decimal import Decimal
        from apps.payments.models import PaymentRefund
        from apps.payments.refunds import request_booking_refunds, reconcile_gateway_refund
        from apps.wallet.models import WalletTransaction

        gateway = gateway_client.return_value
        gateway.payment.refund.return_value = {
            "id": "rfnd_service_100",
            "status": "pending",
        }

        refunds = request_booking_refunds(self.cancelled_booking)
        refund = refunds.get(payment=self.payment)
        self.wallet.refresh_from_db()

        self.assertEqual(refund.amount, Decimal("100.00"))
        self.assertEqual(refund.wallet_amount, Decimal("30.00"))
        self.assertEqual(refund.gateway_amount, Decimal("70.00"))
        self.assertEqual(refund.status, PaymentRefund.Status.PENDING)
        self.assertEqual(self.wallet.balance, Decimal("30.00"))
        self.assertEqual(
            WalletTransaction.objects.filter(
                reference_id=f"payment-refund:{refund.pk}:wallet",
                status=WalletTransaction.Status.COMPLETED,
            ).count(),
            1,
        )
        gateway.payment.refund.assert_called_once_with(
            "pay_refund_lifecycle",
            {
                "amount": 7000,
                "notes": {
                    "airway_refund_id": str(refund.pk),
                    "airway_booking_id": str(self.cancelled_booking.pk),
                    "reason": PaymentRefund.Reason.CUSTOMER_CANCELLATION,
                },
            },
        )

        # Repeated cancellation/refund scheduling cannot create another refund
        # or credit the wallet twice.
        request_booking_refunds(self.cancelled_booking)
        self.wallet.refresh_from_db()
        self.assertEqual(self.wallet.balance, Decimal("30.00"))
        self.assertEqual(PaymentRefund.objects.filter(booking=self.cancelled_booking).count(), 1)
        gateway.payment.refund.assert_called_once()

        reconcile_gateway_refund(
            "rfnd_service_100", "refund.processed", "processed"
        )
        refund.refresh_from_db()
        self.assertEqual(refund.status, PaymentRefund.Status.PROCESSED)
        self.assertIsNotNone(refund.processed_at)

        # The customer order endpoint must expose refunds on the matching service line.
        response = self.client.get(f"/api/v1/bookings/orders/{self.order.pk}/")
        self.assertEqual(response.status_code, 200)
        line = next(
            item for item in response.data["items"]
            if item["booking_id"] == self.cancelled_booking.pk
        )
        self.assertEqual(len(line["refunds"]), 1)
        self.assertEqual(line["refunds"][0]["id"], refund.pk)
        self.assertEqual(line["refunds"][0]["status"], PaymentRefund.Status.PROCESSED)

    @patch("apps.payments.refunds.razorpay.Client")
    def test_gateway_failure_keeps_refund_unsettled_and_wallet_credit_idempotent(self, gateway_client):
        from decimal import Decimal
        from apps.payments.models import PaymentRefund
        from apps.payments.refunds import request_booking_refunds, reconcile_gateway_refund

        gateway = gateway_client.return_value
        gateway.payment.refund.return_value = {
            "id": "rfnd_service_failed",
            "status": "pending",
        }
        refunds = request_booking_refunds(self.cancelled_booking)
        refund = refunds.get(payment=self.payment)

        reconcile_gateway_refund(
            "rfnd_service_failed", "refund.failed", "failed"
        )
        refund.refresh_from_db()
        self.wallet.refresh_from_db()
        self.assertEqual(refund.status, PaymentRefund.Status.FAILED)
        self.assertEqual(self.wallet.balance, Decimal("30.00"))
        self.assertEqual(refund.gateway_amount, Decimal("70.00"))


class CustomerCartIssuePhotoAPITest(BookingAPITestMixin, TestCase):
    """Electrical issue details remain private and survive cart checkout."""

    provide_coverage = True

    def setUp(self):
        import tempfile
        from django.test.utils import override_settings

        self.private_root = tempfile.mkdtemp(prefix="airway-private-uploads-")
        self._private_settings = override_settings(PRIVATE_UPLOAD_ROOT=self.private_root)
        self._private_settings.enable()

        self.client = APIClient()
        self.customer = self._create_user("+919876543321")
        self.client.force_authenticate(user=self.customer)
        self.category = Category.objects.create(title="Electrical", slug="electrical")
        self.service = self._create_service(self.category, title="Electrical Repair")
        self.service.booking_mode = Service.BookingMode.INSPECTION
        self.service.visit_fee = Decimal("125.00")
        self.service.save(update_fields=["booking_mode", "visit_fee", "updated_at"])
        self.variant = self._create_variant(self.service, price=500, mrp=600)
        self.address = self._create_address(self.customer)
        self.cart = CustomerCart.objects.create(
            customer=self.customer,
            address=self.address,
        )
        self.cart_item = CartItem.objects.create(
            cart=self.cart,
            service=self.service,
            variant=self.variant,
            quantity=1,
            notes="Fan makes a grinding noise",
            category_answers={"room": "Bedroom"},
            pricing_snapshot={"line_total": "625.00"},
        )

    def tearDown(self):
        import shutil
        self._private_settings.disable()
        shutil.rmtree(self.private_root, ignore_errors=True)
        super().tearDown()

    def _jpeg_upload(self):
        from io import BytesIO
        from PIL import Image
        from django.core.files.uploadedfile import SimpleUploadedFile

        stream = BytesIO()
        Image.new("RGB", (8, 8), color=(30, 90, 60)).save(stream, format="JPEG")
        return SimpleUploadedFile(
            "electrical-issue.jpg",
            stream.getvalue(),
            content_type="image/jpeg",
        )

    def test_inspection_visit_fee_is_included_once_in_cart_snapshot(self):
        serializer = CartItemSerializer(
            data={
                "service": self.service.pk,
                "variant": self.variant.pk,
                "quantity": 1,
                "addon_selections": [],
                "form_answers": {},
                "category_answers": {"room": "Bedroom"},
                "notes": "Fan makes a grinding noise",
            },
            context={"allow_incomplete": True},
        )
        self.assertTrue(serializer.is_valid(), serializer.errors)
        snapshot = serializer.validated_data["_cart_snapshot"]
        self.assertEqual(Decimal(snapshot["base_price"]), Decimal("500.00"))
        self.assertEqual(Decimal(snapshot["visit_fee"]), Decimal("125.00"))
        self.assertEqual(Decimal(snapshot["line_total"]), Decimal("625.00"))

    def test_quantity_pricing_multiplies_package_and_addons_but_not_visit_fee(self):
        addon = AddOn.objects.create(
            service=self.service,
            title="Extra point",
            mrp=120,
            price=100,
        )
        serializer = CartItemSerializer(
            data={
                "service": self.service.pk,
                "variant": self.variant.pk,
                "quantity": 2,
                "addon_selections": [{"id": addon.pk, "quantity": 1}],
                "form_answers": {},
                "category_answers": {"room": "Bedroom"},
                "notes": "",
            },
            context={"allow_incomplete": True},
        )
        self.assertTrue(serializer.is_valid(), serializer.errors)
        snapshot = serializer.validated_data["_cart_snapshot"]
        self.assertEqual(Decimal(snapshot["base_subtotal"]), Decimal("1000.00"))
        self.assertEqual(Decimal(snapshot["addons_subtotal"]), Decimal("200.00"))
        self.assertEqual(Decimal(snapshot["visit_fee"]), Decimal("125.00"))
        self.assertEqual(Decimal(snapshot["line_total"]), Decimal("1325.00"))

    def test_photo_is_private_and_survives_checkout_for_assigned_worker(self):
        upload = self.client.post(
            f"/api/v1/bookings/cart/items/{self.cart_item.pk}/issue-photo/",
            {"photo": self._jpeg_upload()},
            format="multipart",
        )
        self.assertEqual(upload.status_code, 200, upload.data)
        self.cart_item.refresh_from_db()
        stored_path = self.cart_item.category_answers["_airway_issue_photo"]

        cart_response = self.client.get("/api/v1/bookings/cart/")
        self.assertEqual(cart_response.status_code, 200)
        item_data = cart_response.data["items"][0]
        self.assertTrue(item_data["has_issue_photo"])
        self.assertNotIn("_airway_issue_photo", item_data["category_answers"])

        checkout = self.client.post(
            "/api/v1/bookings/cart/checkout/",
            {"items": [{
                "cart_item_id": self.cart_item.pk,
                "scheduled_at": (visit_at_eleven(2)).isoformat(),
            }]},
            format="json",
        )
        self.assertEqual(checkout.status_code, 201, checkout.data)
        booking = Booking.objects.get(pk=checkout.data["items"][0]["booking_id"])
        self.assertEqual(
            booking.customer_answers["_airway_issue_photo"],
            stored_path,
        )
        self.assertEqual(booking.notes, "Fan makes a grinding noise")
        self.assertEqual(Decimal(booking.pricing_snapshot["visit_fee"]), Decimal("125.00"))
        self.assertEqual(Decimal(booking.pricing_snapshot["subtotal"]), Decimal("625.00"))
        self.assertEqual(Decimal(booking.pricing_snapshot["total"]), Decimal("737.50"))
        self.assertFalse(self.cart.items.exists())

        worker_user = self._create_user("+919876543322")
        worker = WorkerProfile.objects.create(user=worker_user)
        BookingAssignment.objects.create(booking=booking, worker=worker)

        worker_client = APIClient()
        worker_client.force_authenticate(user=worker_user)
        photo_response = worker_client.get(
            f"/api/v1/bookings/issue-photos/{booking.pk}/"
        )
        self.assertEqual(photo_response.status_code, 200)
        self.assertEqual(photo_response["Content-Type"], "image/jpeg")

        unrelated_user = self._create_user("+919876543323")
        unrelated_client = APIClient()
        unrelated_client.force_authenticate(user=unrelated_user)
        denied = unrelated_client.get(
            f"/api/v1/bookings/issue-photos/{booking.pk}/"
        )
        self.assertEqual(denied.status_code, 404)

    def test_customer_cannot_upload_to_another_customers_cart_item(self):
        other_user = self._create_user("+919876543324")
        other_client = APIClient()
        other_client.force_authenticate(user=other_user)
        response = other_client.post(
            f"/api/v1/bookings/cart/items/{self.cart_item.pk}/issue-photo/",
            {"photo": self._jpeg_upload()},
            format="multipart",
        )
        self.assertEqual(response.status_code, 404)

    def test_cart_item_delete_removes_its_private_photo(self):
        from django.core.files.storage import FileSystemStorage

        uploaded = self.client.post(
            f"/api/v1/bookings/cart/items/{self.cart_item.pk}/issue-photo/",
            {"photo": self._jpeg_upload()},
            format="multipart",
        )
        self.assertEqual(uploaded.status_code, 200, uploaded.data)
        self.cart_item.refresh_from_db()
        stored_path = self.cart_item.category_answers["_airway_issue_photo"]
        storage = FileSystemStorage(location=self.private_root)
        self.assertTrue(storage.exists(stored_path))

        deleted = self.client.delete(
            f"/api/v1/bookings/cart/items/{self.cart_item.pk}/"
        )
        self.assertEqual(deleted.status_code, 200)
        self.assertFalse(storage.exists(stored_path))


class RecurringWashVisitLedgerTest(BookingAPITestMixin, TestCase):
    def setUp(self):
        self.customer = self._create_user("+919876543390")
        self.address = self._create_address(self.customer)
        category = self._create_category("Car Wash", "recurring-ledger")
        self.service = self._create_service(category, "Monthly Car Wash")
        self.order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.PAID,
            total_amount=Decimal("1000.00"),
        )
        self.first_at = timezone.localtime(timezone.now() + timedelta(days=2)).replace(
            hour=12, minute=0, second=0, microsecond=0
        )
        self.source_booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=self.first_at,
            status=Booking.Status.COMPLETED,
            pricing_snapshot={"total": "1000.00"},
        )
        self.plan = RecurringWashPlan.objects.create(
            order=self.order,
            source_booking=self.source_booking,
            customer=self.customer,
            address=self.address,
            service=self.service,
            frequency=RecurringWashPlan.Frequency.DAILY,
            duration_days=5,
            starts_on=timezone.localtime(self.first_at).date(),
            ends_on=timezone.localtime(self.first_at).date() + timedelta(days=4),
            vehicle_type="Hatchback",
            vehicle_quantity=1,
            quoted_total=Decimal("1000.00"),
            status=RecurringWashPlan.Status.PAID_PENDING_SETUP,
        )

    def test_cancelling_plan_refunds_only_unused_prepaid_visits_to_wallet(self):
        from apps.payments.models import Payment, PaymentRefund
        from apps.payments.refunds import request_recurring_plan_refund
        from apps.wallet.models import Wallet, WalletTransaction
        from apps.bookings.recurring import generate_recurring_wash_visit_ledger

        generate_recurring_wash_visit_ledger(self.plan)
        payment = Payment.objects.create(
            order=self.order,
            customer=self.customer,
            stage=Payment.Stage.BALANCE,
            amount=Decimal("700.00"),
            wallet_amount=Decimal("300.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PAID,
            razorpay_payment_id="pay_recurring_refund_test",
            raw_response={
                "service_allocation_v1": [{
                    "booking_id": self.source_booking.pk,
                    "total": "1000.00",
                    "wallet_amount": "300.00",
                    "gateway_amount": "700.00",
                }]
            },
        )
        with patch("apps.payments.refunds.razorpay.Client") as gateway:
            gateway.return_value.payment.refund.return_value = {
                "id": "rfnd_recurring_test",
                "status": "processed",
            }
            refunds = request_recurring_plan_refund(self.plan)
        self.assertEqual(refunds.count(), 1)
        refund = refunds.get(payment=payment)
        self.assertEqual(refund.amount, Decimal("800.00"))
        self.assertEqual(refund.wallet_amount, Decimal("240.00"))
        self.assertEqual(refund.gateway_amount, Decimal("560.00"))
        self.assertEqual(refund.status, PaymentRefund.Status.PROCESSED)
        wallet = Wallet.objects.get(user=self.customer)
        self.assertEqual(wallet.balance, Decimal("240.00"))
        self.assertTrue(WalletTransaction.objects.filter(
            reference_id=f"payment-refund:{refund.pk}:wallet",
            status=WalletTransaction.Status.COMPLETED,
        ).exists())

    def test_customer_can_reschedule_an_unassigned_recurring_visit(self):
        from apps.bookings.views import CustomerRecurringWashVisitRescheduleView

        visits = __import__(
            "apps.bookings.recurring", fromlist=["generate_recurring_wash_visit_ledger"]
        ).generate_recurring_wash_visit_ledger(self.plan)
        visit = visits[1]
        new_time = timezone.now() + timedelta(days=10)
        client = APIClient()
        client.force_authenticate(user=self.customer)
        with patch("apps.bookings.views.check_service_available"), patch(
            "apps.bookings.views.check_slot_availability"
        ):
            response = client.post(
                f"/api/v1/bookings/recurring-visits/{visit.pk}/reschedule/",
                {"scheduled_at": new_time.isoformat()},
                format="json",
            )
        self.assertEqual(response.status_code, 200, response.data)
        visit.refresh_from_db()
        self.assertEqual(visit.scheduled_at, new_time)
        self.assertEqual(visit.status, RecurringWashVisit.Status.PENDING_SETUP)
        self.assertEqual(visit.admin_notes, "")

    def test_customer_can_cancel_plan_and_preserve_completed_visits(self):
        from apps.bookings.views import CustomerRecurringWashPlanCancelView
        from apps.bookings.recurring import generate_recurring_wash_visit_ledger

        visits = generate_recurring_wash_visit_ledger(self.plan)
        client = APIClient()
        client.force_authenticate(user=self.customer)
        response = client.post(
            f"/api/v1/bookings/recurring-plans/{self.plan.pk}/cancel/",
            {"reason": "No longer required"},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        self.plan.refresh_from_db()
        self.assertEqual(self.plan.status, RecurringWashPlan.Status.CANCELLED)
        visits[0].refresh_from_db()
        visits[1].refresh_from_db()
        self.assertEqual(visits[0].status, RecurringWashVisit.Status.COMPLETED)
        self.assertEqual(visits[1].status, RecurringWashVisit.Status.CANCELLED)

    def test_recurring_celery_tasks_are_scheduled_in_beat(self):
        from config.celery import app
        from apps.bookings.tasks import (
            setup_recurring_wash_visit_bookings,
            dispatch_due_recurring_wash_visits,
        )

        schedule = app.conf.beat_schedule
        self.assertIn("setup-recurring-wash-visits-every-five-minutes", schedule)
        self.assertIn("dispatch-due-recurring-wash-visits-every-minute", schedule)
        self.assertEqual(
            schedule["setup-recurring-wash-visits-every-five-minutes"]["task"],
            setup_recurring_wash_visit_bookings.name,
        )
        self.assertEqual(
            schedule["dispatch-due-recurring-wash-visits-every-minute"]["task"],
            dispatch_due_recurring_wash_visits.name,
        )

    def test_paid_plan_generates_idempotent_daily_visit_ledger_and_allocates_prepaid_value(self):
        from apps.bookings.recurring import generate_recurring_wash_visit_ledger
        from apps.bookings.models import RecurringWashVisit

        visits = generate_recurring_wash_visit_ledger(self.plan)
        self.assertEqual(len(visits), 5)
        self.assertEqual(
            [visit.scheduled_at.date() for visit in visits],
            [timezone.localtime(self.first_at).date() + timedelta(days=offset) for offset in range(5)],
        )
        self.assertEqual(visits[0].booking_id, self.source_booking.id)
        self.assertEqual(visits[0].status, RecurringWashVisit.Status.COMPLETED)
        self.assertTrue(all(visit.prepaid_amount == Decimal("200.00") for visit in visits))
        self.assertEqual(
            len(generate_recurring_wash_visit_ledger(self.plan)),
            5,
        )
        self.assertEqual(RecurringWashVisit.objects.filter(plan=self.plan).count(), 5)
        self.plan.refresh_from_db()
        self.assertEqual(self.plan.status, RecurringWashPlan.Status.PAID_PENDING_SETUP)

    def test_twice_weekly_ledger_uses_a_consistent_three_four_day_cadence(self):
        from apps.bookings.recurring import generate_recurring_wash_visit_ledger

        self.plan.frequency = RecurringWashPlan.Frequency.TWICE_WEEKLY
        self.plan.duration_days = 15
        self.plan.ends_on = self.plan.starts_on + timedelta(days=14)
        self.plan.save(update_fields=["frequency", "duration_days", "ends_on", "updated_at"])
        visits = generate_recurring_wash_visit_ledger(self.plan)
        offsets = [
            (timezone.localtime(visit.scheduled_at).date() - self.plan.starts_on).days
            for visit in visits
        ]
        self.assertEqual(offsets, [0, 3, 7, 10, 14])


    def test_paid_plan_materializes_future_bookings_idempotently_and_activates(self):
        from apps.bookings.models import RecurringWashVisit
        from apps.bookings.recurring import (
            generate_recurring_wash_visit_ledger,
            create_pending_recurring_visit_bookings,
        )

        cover_services(self.service)
        generate_recurring_wash_visit_ledger(self.plan)
        created = create_pending_recurring_visit_bookings(self.plan)
        self.assertEqual(len(created), 4)
        self.assertEqual(
            RecurringWashVisit.objects.filter(
                plan=self.plan,
                status=RecurringWashVisit.Status.BOOKED,
                booking__isnull=False,
            ).count(),
            4,
        )
        self.assertEqual(
            Booking.objects.filter(
                recurring_wash_visit__plan=self.plan
            ).count(),
            5,
        )
        self.assertEqual(create_pending_recurring_visit_bookings(self.plan), [])
        self.plan.refresh_from_db()
        self.assertEqual(self.plan.status, RecurringWashPlan.Status.ACTIVE)
        self.assertEqual(
            sum(
                (visit.prepaid_amount for visit in self.plan.visits.all()),
                Decimal("0.00"),
            ),
            self.plan.quoted_total,
        )

    def test_recurring_visit_dispatch_uses_plan_prepaid_authorization_without_payment_row(self):
        from apps.bookings.models import RecurringWashVisit, WorkerOffer
        from apps.bookings.recurring import (
            generate_recurring_wash_visit_ledger,
            create_pending_recurring_visit_bookings,
        )
        from apps.bookings.dispatcher import DispatcherService

        worker_user = self._create_user("+919876543391")
        worker = WorkerProfile.objects.create(
            latitude=19.0760, longitude=72.8777,
            user=worker_user,
            status=WorkerProfile.Status.APPROVED,
            commission_rate=Decimal("20.00"),
            is_online=True,
            rating_avg=4.8,
        )
        WorkerService.objects.create(worker=worker, service=self.service)
        WorkerZone.objects.create(worker=worker, zone=self.address.zone)
        for weekday in range(7):
            WorkerSchedule.objects.create(
                worker=worker,
                weekday=weekday,
                start_time="00:00:00",
                end_time="23:59:59",
                is_active=True,
            )

        generate_recurring_wash_visit_ledger(self.plan)
        create_pending_recurring_visit_bookings(self.plan)
        visit = self.plan.visits.filter(booking__isnull=False).order_by("visit_number").last()
        booking = visit.booking
        booking.notes = "Call +919876543210 or email help@example.com."
        booking.save(update_fields=["notes", "updated_at"])
        self.assertFalse(hasattr(booking, "payment"))
        offers = DispatcherService.dispatch_offers(booking)
        self.assertEqual(len(offers), 1)
        self.assertEqual(offers[0].worker_id, worker.pk)
        self.assertEqual(offers[0].status, WorkerOffer.Status.PENDING)
        notice = Notification.objects.get(
            user=worker_user,
            data__recurring_visit_id=visit.pk,
        )
        for private_field in ("customer_total", "advance_received", "remaining_balance", "address", "customer_phone"):
            self.assertNotIn(private_field, notice.data)
        self.assertIn("service_area", notice.data)
        self.assertNotIn(self.address.full_address, notice.body)
        self.assertIn("[contact hidden]", notice.data["customer_instructions"])
        self.assertNotIn("+919876543210", notice.data["customer_instructions"])
        self.assertNotIn("help@example.com", notice.data["customer_instructions"])
        self.assertIn("worker_payout", notice.data)

        worker_client = APIClient()
        worker_client.force_authenticate(user=worker_user)
        accepted = worker_client.post(
            f"/api/v1/workers/offers/{offers[0].pk}/accept/",
            format="json",
        )
        self.assertEqual(accepted.status_code, 200, accepted.data)
        visit.refresh_from_db()
        booking.refresh_from_db()
        self.assertEqual(booking.status, Booking.Status.ASSIGNED)
        self.assertEqual(visit.status, RecurringWashVisit.Status.BOOKED)

        started = self._start_job_with_arrival_otp(
            worker_client, booking.pk, self.customer
        )
        self.assertEqual(started.status_code, 200, started.data)
        visit.refresh_from_db()
        self.assertEqual(visit.status, RecurringWashVisit.Status.IN_PROGRESS)


class CustomerBookingRescheduleAPITest(BookingAPITestMixin, TestCase):
    provide_coverage = True

    def setUp(self):
        self.customer = self._create_user("+919876543298")
        self.address = self._create_address(self.customer)
        self.category = self._create_category("Reschedule", "reschedule")
        self.service = self._create_service(self.category)
        self.client = APIClient()
        self.client.force_authenticate(self.customer)
        self.original_time = visit_at_eleven(3)
        self.new_time = visit_at_eleven(5)

    def _booking(self, service=None, scheduled_at=None, status=Booking.Status.CONFIRMED):
        return Booking.objects.create(
            customer=self.customer,
            service=service or self.service,
            address=self.address,
            booking_mode=Booking.BookingMode.SCHEDULED,
            scheduled_at=scheduled_at or self.original_time,
            status=status,
            pricing_snapshot={"quantity": 1, "total": "500.00"},
        )

    @patch("apps.bookings.views.check_slot_availability")
    @patch("apps.bookings.views.check_service_available")
    @patch("apps.bookings.dispatcher.DispatcherService.dispatch_offers")
    def test_customer_can_reschedule_an_unassigned_standalone_booking(
        self, dispatch_offers, check_service, check_slot
    ):
        from apps.bookings.models import BookingStatusHistory
        booking = self._booking()
        response = self.client.post(
            f"/api/v1/bookings/{booking.pk}/reschedule/",
            {"scheduled_at": self.new_time.isoformat()},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        booking.refresh_from_db()
        self.assertEqual(booking.scheduled_at, self.new_time)
        check_slot.assert_called_once()
        self.assertEqual(
            BookingStatusHistory.objects.filter(
                booking=booking, changed_by=self.customer
            ).count(),
            1,
        )

    @patch("apps.bookings.views.check_slot_availability")
    @patch("apps.bookings.views.check_service_available")
    def test_shared_appointment_reschedules_all_active_order_services(
        self, check_service, check_slot
    ):
        from apps.bookings.models import BookingStatusHistory

        second_service = self._create_service(
            self.category, "Second service"
        )
        first = self._booking()
        second = self._booking(service=second_service)
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            total_amount=Decimal("1000.00"),
            metadata={
                "scheduling_v1": {
                    "mode": "same_appointment",
                    "shared_appointment_at": self.original_time.isoformat(),
                }
            },
        )
        OrderItem.objects.create(order=order, booking=first, line_total=Decimal("500.00"))
        OrderItem.objects.create(order=order, booking=second, line_total=Decimal("500.00"))

        detail = self.client.get(f"/api/v1/bookings/orders/{order.pk}/")
        self.assertEqual(detail.status_code, 200, detail.data)
        self.assertTrue(all(item["can_reschedule"] for item in detail.data["items"]))

        response = self.client.post(
            f"/api/v1/bookings/{first.pk}/reschedule/",
            {"scheduled_at": self.new_time.isoformat()},
            format="json",
        )
        self.assertEqual(response.status_code, 200, response.data)
        first.refresh_from_db()
        second.refresh_from_db()
        order.refresh_from_db()
        self.assertEqual(first.scheduled_at, self.new_time)
        self.assertEqual(second.scheduled_at, self.new_time)
        self.assertEqual(
            order.metadata["scheduling_v1"]["shared_appointment_at"],
            self.new_time.isoformat(),
        )
        self.assertEqual(check_slot.call_count, 2)
        self.assertEqual(
            BookingStatusHistory.objects.filter(
                booking__in=[first, second], changed_by=self.customer
            ).count(),
            2,
        )

    @patch("apps.bookings.views.check_slot_availability")
    @patch("apps.bookings.views.check_service_available")
    def test_separate_appointments_reschedule_only_selected_order_service(
        self, check_service, check_slot
    ):
        first = self._booking()
        second_original_time = self.original_time + timedelta(hours=2)
        second = self._booking(
            service=self._create_service(self.category, "Separate service"),
            scheduled_at=second_original_time,
        )
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            total_amount=Decimal("1000.00"),
            metadata={
                "scheduling_v1": {
                    "mode": "separate",
                    "shared_appointment_at": None,
                }
            },
        )
        OrderItem.objects.create(order=order, booking=first, line_total=Decimal("500.00"))
        OrderItem.objects.create(order=order, booking=second, line_total=Decimal("500.00"))

        response = self.client.post(
            f"/api/v1/bookings/{first.pk}/reschedule/",
            {"scheduled_at": self.new_time.isoformat()},
            format="json",
        )

        self.assertEqual(response.status_code, 200, response.data)
        first.refresh_from_db()
        second.refresh_from_db()
        order.refresh_from_db()
        self.assertEqual(first.scheduled_at, self.new_time)
        self.assertEqual(second.scheduled_at, second_original_time)
        self.assertEqual(response.data["rescheduled_booking_ids"], [first.pk])
        self.assertEqual(order.metadata["scheduling_v1"]["mode"], "separate")
        self.assertEqual(check_slot.call_count, 1)

    def test_assigned_booking_cannot_be_rescheduled(self):
        booking = self._booking(status=Booking.Status.ASSIGNED)
        response = self.client.post(
            f"/api/v1/bookings/{booking.pk}/reschedule/",
            {"scheduled_at": self.new_time.isoformat()},
            format="json",
        )
        self.assertEqual(response.status_code, 409)
        booking.refresh_from_db()
        self.assertEqual(booking.scheduled_at, self.original_time)

    @patch("apps.bookings.views.check_slot_availability", side_effect=SlotConflictError("Slot is already booked."))
    @patch("apps.bookings.views.check_service_available")
    def test_slot_conflict_keeps_original_booking_time(
        self, check_service, check_slot
    ):
        from apps.bookings.services import SlotConflictError
        booking = self._booking()
        response = self.client.post(
            f"/api/v1/bookings/{booking.pk}/reschedule/",
            {"scheduled_at": self.new_time.isoformat()},
            format="json",
        )
        self.assertEqual(response.status_code, 409)
        booking.refresh_from_db()
        self.assertEqual(booking.scheduled_at, self.original_time)



class UnpaidCheckoutExpiryTaskTest(BookingAPITestMixin, TestCase):
    """An abandoned unpaid checkout must release its held service slot."""

    def setUp(self):
        self.customer = self._create_user("+919876543701")
        self.category = self._create_category("Checkout expiry", "checkout-expiry")
        self.service = self._create_service(self.category, "Home cleaning")
        self.address = self._create_address(self.customer)

    def _create_old_order(self):
        from apps.bookings.models import Order, OrderItem
        booking = Booking.objects.create(
            customer=self.customer,
            address=self.address,
            service=self.service,
            scheduled_at=timezone.now() + timedelta(days=2),
            status=Booking.Status.PENDING,
        )
        order = Order.objects.create(
            customer=self.customer,
            address=self.address,
            status=Order.Status.AWAITING_ASSIGNMENT,
            total_amount=Decimal("500.00"),
        )
        OrderItem.objects.create(
            order=order, booking=booking, line_total=Decimal("500.00")
        )
        Order.objects.filter(pk=order.pk).update(
            created_at=timezone.now() - timedelta(minutes=20)
        )
        return order, booking

    def test_abandoned_checkout_is_cancelled_and_slot_released(self):
        from apps.bookings.tasks import expire_unpaid_checkouts
        order, booking = self._create_old_order()

        self.assertEqual(expire_unpaid_checkouts(), 1)
        order.refresh_from_db()
        booking.refresh_from_db()
        self.assertEqual(order.status, Order.Status.CANCELLED)
        self.assertEqual(booking.status, Booking.Status.CANCELLED)
        self.assertTrue(booking.status_history.filter(
            to_status=Booking.Status.CANCELLED
        ).exists())
        self.assertTrue(Notification.objects.filter(
            user=self.customer, data__reason="unpaid_checkout_expired"
        ).exists())

    def test_pending_or_paid_payment_protects_checkout_from_expiry(self):
        from apps.bookings.tasks import expire_unpaid_checkouts
        from apps.payments.models import Payment
        order, booking = self._create_old_order()
        payment = Payment.objects.create(
            order=order,
            customer=self.customer,
            amount=Decimal("150.00"),
            method=Payment.Method.RAZORPAY,
            status=Payment.Status.PENDING,
        )

        self.assertEqual(expire_unpaid_checkouts(), 0)
        order.refresh_from_db()
        booking.refresh_from_db()
        self.assertEqual(order.status, Order.Status.AWAITING_ASSIGNMENT)
        self.assertEqual(booking.status, Booking.Status.PENDING)

        payment.status = Payment.Status.PAID
        payment.save(update_fields=["status", "updated_at"])
        self.assertEqual(expire_unpaid_checkouts(), 0)
        order.refresh_from_db()
        self.assertEqual(order.status, Order.Status.AWAITING_ASSIGNMENT)


@skipUnless(connection.vendor == "postgresql", "Concurrent row-lock test requires PostgreSQL")
class ConcurrentServiceSlotReservationTest(BookingAPITestMixin, TransactionTestCase):
    """Two customers racing for one service/time must never both reserve it."""

    reset_sequences = True

    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        # TransactionTestCase flushes the whole database, including the opening
        # chart installed by migrations. Keep the original test chart available
        # for a subsequent --keepdb run without creating any missing accounts.
        from apps.finance.models import FinanceAccount
        chart = list(FinanceAccount.objects.values(
            "code", "name", "account_type", "normal_balance", "is_active",
        ))
        cls.addClassCleanup(cls._restore_opening_chart, chart)

    @staticmethod
    def _restore_opening_chart(chart):
        from apps.finance.models import FinanceAccount
        if chart and not FinanceAccount.objects.exists():
            FinanceAccount.objects.bulk_create([FinanceAccount(**row) for row in chart])

    def setUp(self):
        self.first_customer = self._create_user("+919876543711")
        self.second_customer = self._create_user("+919876543712")
        category = self._create_category("Concurrency", "concurrency")
        self.service = self._create_service(category, "Concurrent slot service")
        self.first_address = self._create_address(self.first_customer, "first")
        self.second_address = self._create_address(self.second_customer, "second")
        self.scheduled_at = timezone.now() + timedelta(days=2)

    def test_only_one_customer_can_reserve_the_same_service_slot_concurrently(self):
        from django.db import close_old_connections
        from apps.bookings.services import check_slot_availability, SlotConflictError

        start_gate = threading.Barrier(2)
        service_id = self.service.pk
        scheduled_at = self.scheduled_at
        service_duration = self.service.duration_minutes or 60
        attempts = [
            (self.first_customer.pk, self.first_address.pk),
            (self.second_customer.pk, self.second_address.pk),
        ]

        def reserve(customer_id, address_id):
            close_old_connections()
            try:
                start_gate.wait(timeout=10)
                with transaction.atomic():
                    service = Service.objects.get(pk=service_id)
                    customer = User.objects.get(pk=customer_id)
                    address = Address.objects.get(pk=address_id)
                    check_slot_availability(
                        service=service,
                        scheduled_at=scheduled_at,
                        duration_minutes=service_duration,
                        booking_mode=Booking.BookingMode.SCHEDULED,
                    )
                    Booking.objects.create(
                        customer=customer,
                        address=address,
                        service=service,
                        scheduled_at=scheduled_at,
                        status=Booking.Status.PENDING,
                    )
                return "reserved"
            except SlotConflictError:
                return "conflict"
            finally:
                close_old_connections()

        from concurrent.futures import ThreadPoolExecutor
        with ThreadPoolExecutor(max_workers=2) as pool:
            results = list(pool.map(lambda pair: reserve(*pair), attempts))

        self.assertCountEqual(results, ["reserved", "conflict"])
        self.assertEqual(
            Booking.objects.filter(
                service=self.service,
                scheduled_at=self.scheduled_at,
                status=Booking.Status.PENDING,
            ).count(),
            1,
        )
