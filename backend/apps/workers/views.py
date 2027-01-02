import logging
import uuid
from datetime import timedelta
from decimal import Decimal

from django.conf import settings
from django.core.files.storage import FileSystemStorage
from django.core.exceptions import ValidationError as DjangoValidationError
from django.db import transaction
from django.db.models import Count, Prefetch, Q, Sum
from django import forms
from rest_framework import status, permissions, viewsets
from rest_framework.decorators import action
from rest_framework.permissions import IsAuthenticated
from rest_framework.response import Response
from rest_framework.parsers import MultiPartParser, FormParser
from rest_framework.views import APIView
from django.utils import timezone

from apps.accounts.models import Address, Referral, User
from apps.catalog.models import Service, ServiceInspectionRate
from apps.core.coverage import resolve_address_zone, valid_pin
from .eligibility import registered_pool, coverage_matrix
from apps.bookings.models import Booking, BookingStatusHistory, BookingAssignment, BookingStartOTPException, WorkerOffer, BookingQuote, BookingWorkEvidence, Order, OrderItem, AppointmentGroup
from apps.bookings.extra_work import WorkerExtraWorkProposalView
from apps.notifications.models import Notification
from . import payout_banks
from .eligibility import worker_contact_access, mask_personal_contact_details
from apps.wallet.models import WalletTransaction
from apps.ratings.public import customer_reputation_summary

logger = logging.getLogger(__name__)


def _refund_worker_rejected_booking(booking_id):
    from apps.bookings.follow_up import run_refund
    run_refund(booking_id)


from .missions import reward_preview
from .models import (
    WorkerProfile,
    WorkerPayoutBank,
    WorkerService,
    WorkerSchedule,
    WorkerLeave,
    WorkerDocument,
    WorkerJobStreak,
    WorkerRewardWallet,
    WorkerRewardTransaction,
    WorkerRewardWithdrawal,
    WorkerMonthlyMissionProgress,
    WorkerReferralSettings,
    WorkerEarning,
    WorkerWithdrawalRequest,
)
from .serializers import (
    WorkerProfileSerializer,
    WorkerProfileUpdateSerializer,
    WorkerDocumentSerializer,
    WorkerServiceSerializer,
    WorkerScheduleSerializer,
    WorkerLeaveSerializer,
    WorkerLeaveRequestSerializer,
    WorkerJobStreakSerializer,
)


class NearbyWorkersView(APIView):
    """Return approved, online workers within range of the service pin."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        address_id = request.query_params.get("address_id")
        addresses = Address.objects.filter(
            user=request.user, deleted_at__isnull=True,
        ).select_related("zone")

        if address_id:
            if not address_id.isascii() or not address_id.isdecimal() or len(address_id) > 18:
                return Response({"detail": "Choose a valid saved address."}, status=400)
            address = addresses.filter(pk=address_id).first()
            if address is None:
                return Response({"detail": "Saved address not found."}, status=status.HTTP_404_NOT_FOUND)
        else:
            address = addresses.filter(is_default=True).first() or addresses.order_by("-id").first()

        if address is None:
            return Response({"count": 0, "results": [], "message": "Add a saved address to check local partner availability."})

        zone = resolve_address_zone(address)
        if not zone:
            return Response({"count": 0, "results": [], "message": "This address is outside current coverage."})

        available, _ = coverage_matrix(address, zone)
        results = []
        for worker in registered_pool(address, zone, online_only=True).select_related("user"):
            service_rows = WorkerService.objects.filter(
                worker=worker, service_id__in=available,
                service__is_active=True,
                service__category__is_active=True,
            ).select_related("service").order_by("service__sort_order", "service__title")
            service_titles = list(service_rows.values_list("service__title", flat=True))
            if not service_titles:
                continue

            user = worker.user
            name = (user.name or "").strip() or "Verified partner"
            rating = getattr(worker, "rating_avg", None)
            results.append({
                "id": worker.pk,
                "name": name,
                "rating": float(rating) if rating is not None else None,
                "services": service_titles,
                "is_online": True,
            })

        results.sort(key=lambda item: (item["rating"] is None, -(item["rating"] or 0)))
        return Response({"count": len(results), "results": results})


class WorkerProfileView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        profile = WorkerProfile.objects.filter(user=request.user).first()
        if profile is None:
            return Response({
                "id": None,
                "status": "no_profile",
                "is_online": False,
                "rating_avg": None,
                "experience_years": None,
                "payout_bank": None,
                "photo_url": None,
            })
        serializer = WorkerProfileSerializer(profile)
        return Response(serializer.data)

    @transaction.atomic
    def put(self, request):
        if any(key in request.data for key in ("upi_id", "payout_bank", "account_number", "ifsc")):
            return Response({"detail": "Use bank verification to change your payout account."}, status=400)
        profiles = WorkerProfile.objects.select_for_update()
        if "bank_verification" in request.data:
            profile = profiles.filter(user=request.user).first()
            if not profile:
                return Response({"bank_verification": ["Add the account during worker signup."]}, status=400)
            details = payout_banks.confirmation(request.user, request.data["bank_verification"], profile)
        else:
            profile, _ = profiles.get_or_create(user=request.user)
            details = None
        serializer = WorkerProfileUpdateSerializer(profile, data=request.data, partial=True)
        serializer.is_valid(raise_exception=True)
        serializer.save()
        if details:
            WorkerPayoutBank.objects.update_or_create(worker=profile, defaults=details)
        return Response(WorkerProfileSerializer(profile).data)

    def patch(self, request):
        return self.put(request)


class WorkerLeaveListView(APIView):
    permission_classes = [IsAuthenticated]

    def _worker(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return None
        if profile.status != WorkerProfile.Status.APPROVED:
            return None
        return profile

    def get(self, request):
        profile = self._worker(request)
        if profile is None:
            return Response({"detail": "An approved worker profile is required."}, status=status.HTTP_403_FORBIDDEN)
        leaves = WorkerLeave.objects.filter(worker=profile).prefetch_related("history__changed_by").select_related("reviewed_by")
        return Response(WorkerLeaveSerializer(leaves, many=True).data)

    def post(self, request):
        profile = self._worker(request)
        if profile is None:
            return Response({"detail": "An approved worker profile is required."}, status=status.HTTP_403_FORBIDDEN)
        serializer = WorkerLeaveRequestSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        from .leave_management import request_worker_leave
        leave = request_worker_leave(worker=profile, **serializer.validated_data)
        return Response(WorkerLeaveSerializer(leave).data, status=status.HTTP_201_CREATED)


class WorkerLeaveDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def delete(self, request, leave_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        leave = WorkerLeave.objects.filter(worker=profile, pk=leave_id).first()
        if leave is None:
            return Response({"detail": "Leave request not found."}, status=status.HTTP_404_NOT_FOUND)
        from .leave_management import cancel_worker_leave
        cancel_worker_leave(leave=leave, worker=profile)
        return Response(status=status.HTTP_204_NO_CONTENT)


class WorkerServiceListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        services = WorkerService.objects.filter(worker=profile).select_related("service", "service__category")
        serializer = WorkerServiceSerializer(services, many=True)
        return Response(serializer.data)

    def post(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        service_id = request.data.get("service")
        if not service_id:
            return Response({"service": ["This field is required."]}, status=status.HTTP_400_BAD_REQUEST)
        try:
            service = Service.objects.get(pk=int(service_id), is_active=True, category__is_active=True)
        except (Service.DoesNotExist, ValueError, TypeError):
            return Response({"service": ["Invalid service."]}, status=status.HTTP_400_BAD_REQUEST)
        capabilities = request.data.get("capabilities", [])
        if not isinstance(capabilities, list):
            return Response({"capabilities": ["Provide a list of task capabilities."]}, status=400)
        normalized = list(dict.fromkeys(str(item).strip() for item in capabilities if str(item).strip()))
        obj, created = WorkerService.objects.get_or_create(worker=profile, service=service, defaults={"capabilities": normalized})
        if not created and obj.capabilities != normalized:
            obj.capabilities = normalized
            obj.capabilities_verified = False
            obj.save(update_fields=["capabilities", "capabilities_verified", "updated_at"])
        serializer = WorkerServiceSerializer(obj)
        return Response(serializer.data, status=status.HTTP_201_CREATED if created else status.HTTP_200_OK)


class WorkerServiceDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def delete(self, request, service_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        try:
            obj = WorkerService.objects.get(worker=profile, service_id=service_id)
        except WorkerService.DoesNotExist:
            return Response({"detail": "Service link not found."}, status=status.HTTP_404_NOT_FOUND)
        obj.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)


class WorkerZoneListView(APIView):
    permission_classes = [IsAuthenticated]

    def _worker(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return None
        if profile.status != WorkerProfile.Status.APPROVED:
            return None
        return profile

    def get(self, request):
        profile = self._worker(request)
        if profile is None:
            return Response({"detail": "An approved worker profile is required."}, status=status.HTTP_403_FORBIDDEN)
        return Response(WorkerProfileSerializer(profile).data["zones"])

    def post(self, request):
        return Response({"detail": "Your registered map pin sets your service radius automatically."}, status=410)


class WorkerZoneChangeRequestListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        return Response([])


class WorkerZoneDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def delete(self, request, zone_id):
        return Response({"detail": "Your registered map pin sets your service radius automatically."}, status=410)


class WorkerScheduleListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        schedules = WorkerSchedule.objects.filter(worker=profile)
        serializer = WorkerScheduleSerializer(schedules, many=True)
        return Response(serializer.data)

    def post(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "An approved worker profile is required."}, status=status.HTTP_403_FORBIDDEN)
        serializer = WorkerScheduleSerializer(data=request.data)
        serializer.is_valid(raise_exception=True)
        values = serializer.validated_data
        if values.get("is_active", True):
            existing = WorkerSchedule.objects.filter(
                worker=profile, weekday=values["weekday"], is_active=True,
            )
            if existing.filter(
                start_time__lt=values["end_time"],
                end_time__gt=values["start_time"],
            ).exists():
                return Response(
                    {"detail": "This working-hours window overlaps an existing window."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
        obj = serializer.save(worker=profile)
        return Response(WorkerScheduleSerializer(obj).data, status=status.HTTP_201_CREATED)


    @transaction.atomic
    def put(self, request):
        """Replace weekly hours while preserving all accepted appointments."""
        try:
            profile = WorkerProfile.objects.select_for_update().get(user=request.user)
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Only approved workers can update working hours."}, status=status.HTTP_403_FORBIDDEN)
        rows = request.data.get("schedules") if isinstance(request.data, dict) else request.data
        if not isinstance(rows, list) or not rows:
            return Response({"schedules": ["Select at least one working day and provide its hours."]}, status=status.HTTP_400_BAD_REQUEST)
        serializer = WorkerScheduleSerializer(data=rows, many=True)
        serializer.is_valid(raise_exception=True)
        proposed = list(serializer.validated_data)
        by_day = {}
        for row in proposed:
            if row.get("is_active", True):
                by_day.setdefault(row["weekday"], []).append((row["start_time"], row["end_time"]))
        for windows in by_day.values():
            windows.sort()
            if any(current[0] < previous[1] for previous, current in zip(windows, windows[1:])):
                return Response({"schedules": ["Working-hour windows on the same day cannot overlap."]}, status=status.HTTP_400_BAD_REQUEST)
        from apps.bookings.dispatcher import DispatcherService
        from apps.bookings.models import Booking
        assignments = BookingAssignment.objects.select_for_update(of=("self",)).filter(worker=profile, booking__status__in=(Booking.Status.CONFIRMED, Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS)).select_related("booking__service", "booking__variant", "booking__appointment_group")
        for assignment in assignments:
            for start_at, end_at in DispatcherService._assigned_booking_intervals(assignment.booking):
                local_start, local_end = timezone.localtime(start_at), timezone.localtime(end_at)
                if local_start.date() != local_end.date():
                    return Response({"detail": "Schedule cannot be changed because an accepted booking crosses local midnight."}, status=status.HTTP_409_CONFLICT)
                covered = any(row.get("is_active", True) and row["weekday"] == local_start.weekday() and row["start_time"] <= local_start.time() and row["end_time"] >= local_end.time() for row in proposed)
                if not covered:
                    return Response({"detail": "Schedule update blocked because it would exclude an accepted booking.", "conflicting_booking_id": assignment.booking_id, "next_step": "Complete or safely reschedule the accepted booking before changing these hours."}, status=status.HTTP_409_CONFLICT)
        WorkerSchedule.objects.filter(worker=profile).delete()
        WorkerSchedule.objects.bulk_create([WorkerSchedule(worker=profile, weekday=row["weekday"], start_time=row["start_time"], end_time=row["end_time"], is_active=row.get("is_active", True)) for row in proposed])
        saved = WorkerSchedule.objects.filter(worker=profile)
        return Response(WorkerScheduleSerializer(saved, many=True).data, status=status.HTTP_200_OK)

class WorkerScheduleDetailView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def delete(self, request, schedule_id):
        try:
            profile = WorkerProfile.objects.select_for_update().get(user=request.user)
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "An approved worker profile is required."}, status=status.HTTP_403_FORBIDDEN)
        try:
            obj = WorkerSchedule.objects.select_for_update().get(pk=schedule_id, worker=profile)
        except WorkerSchedule.DoesNotExist:
            return Response({"detail": "Schedule not found."}, status=status.HTTP_404_NOT_FOUND)

        from apps.bookings.dispatcher import DispatcherService
        active_statuses = (
            Booking.Status.CONFIRMED, Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS,
        )
        assignments = BookingAssignment.objects.select_for_update(of=("self",)).filter(
            worker=profile, booking__status__in=active_statuses,
        ).select_related("booking__service", "booking__variant", "booking__appointment_group")
        remaining = WorkerSchedule.objects.filter(worker=profile, is_active=True).exclude(pk=obj.pk)
        for assignment in assignments:
            for start_at, end_at in DispatcherService._assigned_booking_intervals(assignment.booking):
                local_start, local_end = timezone.localtime(start_at), timezone.localtime(end_at)
                if local_start.date() != local_end.date() or not remaining.filter(
                    weekday=local_start.weekday(),
                    start_time__lte=local_start.time(),
                    end_time__gte=local_end.time(),
                ).exists():
                    return Response({
                        "detail": "This working-hours entry is required for an accepted booking and cannot be removed yet.",
                        "conflicting_booking_id": assignment.booking_id,
                    }, status=status.HTTP_409_CONFLICT)
        obj.delete()
        return Response(status=status.HTTP_204_NO_CONTENT)


class WorkerOnboardingView(APIView):
    """Create a complete worker application only after validating every submitted field."""
    permission_classes = [IsAuthenticated]

    @staticmethod
    def _list_value(value, field_name):
        import json

        if isinstance(value, str):
            try:
                parsed = json.loads(value)
            except (TypeError, ValueError):
                parsed = [part.strip() for part in value.split(",") if part.strip()]
            value = parsed if isinstance(parsed, list) else [parsed]
        elif isinstance(value, (list, tuple)) and len(value) == 1 and isinstance(value[0], str):
            # Multipart clients may send a JSON-encoded array as one form value.
            # QueryDict.getlist() then returns e.g. ['[1, 2]']; unwrap that array
            # while preserving repeated form values such as ['1', '2'].
            try:
                parsed = json.loads(value[0])
            except (TypeError, ValueError):
                parsed = None
            if isinstance(parsed, list):
                value = parsed

        if not isinstance(value, (list, tuple)):
            raise DjangoValidationError({field_name: "Provide a list of selected IDs."})
        try:
            values = [int(item) for item in value]
        except (TypeError, ValueError):
            raise DjangoValidationError({field_name: "Every selected value must be a valid ID."})
        if not values or len(values) != len(set(values)):
            raise DjangoValidationError({field_name: "Select at least one unique value."})
        return values

    @transaction.atomic
    def post(self, request):
        if WorkerProfile.objects.filter(user=request.user).exists():
            return Response(
                {"detail": "Worker application already exists."},
                status=status.HTTP_409_CONFLICT,
            )

        data = request.data
        profile_photo = data.get("profile_photo")
        if not profile_photo:
            return Response({"profile_photo": ["This field is required."]}, status=400)
        if profile_photo.size > 5 * 1024 * 1024:
            return Response({"profile_photo": ["File size must not exceed 5MB."]}, status=400)
        try:
            from PIL import Image as PILImage
            profile_photo.seek(0)
            PILImage.open(profile_photo).verify()
            profile_photo.seek(0)
        except Exception:
            return Response({"profile_photo": ["Upload a valid image." ]}, status=400)

        try:
            # Multipart requests encode repeated list fields as QueryDict values.
            # getlist() preserves every selected ID; JSON requests keep their native lists.
            service_values = data.getlist("services") if hasattr(data, "getlist") else data.get("services")
            service_ids = self._list_value(service_values, "services")
            import json
            raw_capabilities = data.get("service_capabilities", {})
            if isinstance(raw_capabilities, str):
                raw_capabilities = json.loads(raw_capabilities)
            if not isinstance(raw_capabilities, dict):
                return Response({"service_capabilities": ["Provide tasks for each selected service."]}, status=400)
            service_capabilities = {}
            for raw_id, raw_tasks in raw_capabilities.items():
                try:
                    service_id = int(raw_id)
                except (TypeError, ValueError):
                    return Response({"service_capabilities": ["Invalid service ID."]}, status=400)
                if not isinstance(raw_tasks, list):
                    return Response({"service_capabilities": ["Tasks must be a list."]}, status=400)
                tasks = list(dict.fromkeys(str(task).strip() for task in raw_tasks if str(task).strip()))
                if len(tasks) > 100 or any(len(task) > 150 for task in tasks):
                    return Response({"service_capabilities": ["Each service can include up to 100 task names, each up to 150 characters."]}, status=400)
                service_capabilities[service_id] = tasks
            if set(service_capabilities) != set(service_ids):
                return Response({"service_capabilities": ["Submit task capabilities for every selected service only."]}, status=400)
            raw_experience = data.get("service_experience_years", {})
            if isinstance(raw_experience, str):
                raw_experience = json.loads(raw_experience)
            if not isinstance(raw_experience, dict):
                return Response({"service_experience_years": ["Provide experience for each selected service."]}, status=400)
            service_experience = {}
            for raw_id, raw_years in raw_experience.items():
                try:
                    service_id, years = int(raw_id), int(raw_years)
                except (TypeError, ValueError):
                    return Response({"service_experience_years": ["Experience must be a whole number of years."]}, status=400)
                if years < 0 or years > 60:
                    return Response({"service_experience_years": ["Experience must be between 0 and 60 years."]}, status=400)
                service_experience[service_id] = years
            if service_experience and set(service_experience) != set(service_ids):
                return Response({"service_experience_years": ["Provide experience for every selected service only."]}, status=400)
            services = list(Service.objects.filter(
                pk__in=service_ids, is_active=True, category__is_active=True
            ))
            if len(services) != len(service_ids):
                return Response({"services": ["One or more selected services are invalid or inactive."]}, status=400)


            experience = int(data.get("experience_years", 0) or 0)
            if experience < 0 or experience > 60:
                return Response({"experience_years": ["Enter experience between 0 and 60 years."]}, status=400)

            schedule_data = data.get("schedule", {})
            if isinstance(schedule_data, str):
                import json
                schedule_data = json.loads(schedule_data)
            if not isinstance(schedule_data, dict):
                return Response({"schedule": ["Provide working hours for each selected weekday."]}, status=400)
            schedules = []
            for weekday_raw, times in schedule_data.items():
                weekday = int(weekday_raw)
                if weekday not in range(7) or not isinstance(times, dict):
                    raise ValueError("Invalid weekday schedule.")
                start_time = forms.TimeField().to_python(times.get("start"))
                end_time = forms.TimeField().to_python(times.get("end"))
                if start_time is None or end_time is None or start_time >= end_time:
                    raise ValueError("Each working day must have an end time after its start time.")
                schedules.append((weekday, start_time, end_time))
            if not schedules:
                return Response({"schedule": ["Select at least one working day and set its hours."]}, status=400)
        except (DjangoValidationError, ValueError, TypeError, KeyError) as exc:
            detail = getattr(exc, "message_dict", None) or {"detail": str(exc)}
            return Response(detail, status=400)

        name = str(data.get("name") or request.user.name).strip()
        email = str(data.get("email") or request.user.email).strip()
        gender = str(data.get("gender") or request.user.gender).strip()
        if gender not in dict(WorkerProfile.Gender.choices):
            gender = ""
        residential_address = str(data.get("residential_address") or "").strip()
        if not name:
            return Response({"name": ["Full name is required."]}, status=400)
        if not email:
            return Response({"email": ["Email address is required."]}, status=400)
        if "@" not in email or "." not in email.rsplit("@", 1)[-1]:
            return Response({"email": ["Enter a valid email address."]}, status=400)
        if not residential_address:
            return Response({"residential_address": ["Residential address is required."]}, status=400)
        if gender not in dict(WorkerProfile.Gender.choices):
            return Response({"gender": ["Choose your gender to continue."]}, status=400)

        try:
            latitude = Decimal(str(data.get("latitude"))) if data.get("latitude") not in (None, "") else None
            longitude = Decimal(str(data.get("longitude"))) if data.get("longitude") not in (None, "") else None
            if not valid_pin(latitude, longitude):
                raise ValueError
            if latitude is not None and not (Decimal("-90") <= latitude <= Decimal("90")):
                raise ValueError
            if longitude is not None and not (Decimal("-180") <= longitude <= Decimal("180")):
                raise ValueError
        except Exception:
            return Response({"location": ["Pin your registered address on the map."]}, status=400)

        referral_code = str(data.get("referral_code") or "").strip().upper()
        referral_referrer = None
        if referral_code:
            if Referral.objects.filter(referred=request.user).exists():
                return Response({"referral_code": ["A referral is already attached to this account."]}, status=400)
            if request.user.referral_code.upper() == referral_code:
                return Response({"referral_code": ["You cannot use your own referral code."]}, status=400)
            referral_referrer = User.objects.filter(
                referral_code__iexact=referral_code, is_active=True,
                worker_profile__status=WorkerProfile.Status.APPROVED,
            ).first()
            if referral_referrer is None:
                return Response({"referral_code": ["Enter a valid referral code from an approved AIRway worker."]}, status=400)
            same_identity = (
                bool(request.user.phone and referral_referrer.phone and request.user.phone == referral_referrer.phone)
                or bool(request.user.email and referral_referrer.email and request.user.email.strip().casefold() == referral_referrer.email.strip().casefold())
                or bool(request.user.firebase_uid and referral_referrer.firebase_uid and request.user.firebase_uid == referral_referrer.firebase_uid)
            )
            if same_identity:
                return Response({"referral_code": ["This referral cannot be applied between matching account identities."]}, status=400)

        if any(key in data for key in ("upi_id", "payout_bank", "account_number", "ifsc")):
            return Response({"bank_verification": ["Use bank verification or add a bank later."]}, status=400)
        bank = payout_banks.confirmation(request.user, data["bank_verification"]) if "bank_verification" in data else None
        profile = WorkerProfile.objects.create(
            user=request.user,
            gender=gender,
            experience_years=experience,
            bio=str(data.get("bio") or "").strip(),
            qualification=str(data.get("qualification") or "").strip(),
            equipment_details=str(data.get("equipment_details") or "").strip(),
            residential_address=residential_address,
            latitude=latitude,
            longitude=longitude,
            landmark=str(data.get("landmark") or "").strip(),
        )
        if bank:
            WorkerPayoutBank.objects.create(worker=profile, **bank)
        request.user.name = name
        request.user.email = email
        if gender:
            request.user.gender = gender
        request.user.save(update_fields=["name", "email", "gender"])

        WorkerService.objects.bulk_create([
            WorkerService(
                worker=profile,
                service=service,
                capabilities=service_capabilities[service.pk],
                experience_years=service_experience.get(service.pk, experience),
            )
            for service in services
        ])
        WorkerSchedule.objects.bulk_create([
            WorkerSchedule(
                worker=profile, weekday=weekday,
                start_time=start_time, end_time=end_time, is_active=True,
            )
            for weekday, start_time, end_time in schedules
        ])
        WorkerDocument.objects.create(
            worker=profile,
            doc_type=WorkerDocument.DocumentType.PHOTO,
            file=profile_photo,
            status=WorkerDocument.Status.PENDING,
        )
        if referral_referrer is not None:
            Referral.objects.create(
                referral_type=Referral.ReferralType.WORKER,
                referrer=referral_referrer,
                referred=request.user,
                applied_ip=request.META.get("REMOTE_ADDR") or None,
            )

        return Response({
            "message": "Worker application submitted. Awaiting admin verification.",
            "status": profile.status,
            "worker_status": profile.status,
            "active_mode": request.user.active_mode,
        }, status=status.HTTP_201_CREATED)


def _worker_payment_label(booking):
    """Return a worker-safe summary of the payment stage for this assigned job."""
    from apps.payments.models import Payment

    recurring_visit = getattr(booking, "recurring_wash_visit", None)
    if recurring_visit and recurring_visit.plan.status in (
        recurring_visit.plan.Status.PAID_PENDING_SETUP,
        recurring_visit.plan.Status.ACTIVE,
    ):
        return (
            f"Prepaid recurring Car Wash plan #{recurring_visit.plan_id}; "
            f"visit {recurring_visit.visit_number} is covered. No payment to collect."
        )

    order_item = getattr(booking, "order_item", None)
    if order_item:
        order = order_item.order
        allocation = (order.metadata or {}).get("payment_allocation_v1", {})
        if allocation:
            advance_paid = Payment.objects.filter(
                order=order,
                stage=Payment.Stage.ADVANCE,
                status=Payment.Status.PAID,
            ).exists()
            from apps.payments.cash_receipts import pending_receipt
            from django.db.models import Q

            balance = Payment.objects.filter(
                Q(appointment_group_id=booking.appointment_group_id) | Q(appointment_group__isnull=True),
                order=order, stage=Payment.Stage.BALANCE, status=Payment.Status.PAID,
            ).first()
            if balance:
                return ("Cash confirmed by customer. No further collection."
                        if balance.method == Payment.Method.COD else "Balance paid. No further collection.")
            if pending_receipt(order, booking.appointment_group_id):
                return "Cash reported. Waiting for customer confirmation."
            if Payment.objects.filter(
                Q(appointment_group_id=booking.appointment_group_id) | Q(appointment_group__isnull=True),
                order=order, stage=Payment.Stage.BALANCE,
            ).exists():
                return "Online balance attempt recorded. Do not collect cash."
            if not advance_paid:
                return "Customer advance payment is pending."
            if booking.booking_mode == Booking.BookingMode.INSPECTION:
                return "Advance received. Check the approved estimate before repair."
            return "Advance received. Balance follows appointment completion OTPs."
        legacy_paid = Payment.objects.filter(
            order=order,
            stage=Payment.Stage.LEGACY,
            status=Payment.Status.PAID,
        ).exists()
        return "Full order payment received." if legacy_paid else "Full order payment pending."

    booking_paid = Payment.objects.filter(
        booking=booking,
        status=Payment.Status.PAID,
    ).exists()
    return "Full booking payment received." if booking_paid else "Booking payment pending."


def _job_earnings(profile):
    return WorkerEarning.objects.filter(worker=profile).prefetch_related(
        "cod_allocations", "cod_remittance_offsets", "recovery_offsets",
    )


def _earning_parts(earning):
    """Reconstruct worker pay before settlement, never the customer price."""
    if not earning:
        return {}
    from .earnings import settled_components
    cash, offset, recovery, prior_paid = settled_components(earning)
    net = earning.net_amount
    return {
        "status": earning.status,
        "payout_before_offsets": str(net + cash + offset + recovery + prior_paid) if net is not None else None,
        "partial_paid_amount": str(prior_paid),
        "reservation_remainder": str(earning.reservation_remainder) if earning.status == WorkerEarning.Status.RESERVED else "0.00",
        "net_amount": str(net) if net is not None else None,
        "cod_cash_retained_amount": str(cash),
        "cod_remittance_offset_amount": str(offset),
        "recovery_offset_amount": str(recovery),
        "settlement_batch_id": earning.settlement_batch_id,
    }


class WorkerJobListView(APIView):
    """Jobs assigned to the current worker."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        status_param = request.query_params.get("status")
        query = (
            BookingAssignment.objects
            .filter(worker=profile)
            .select_related("booking__service", "booking__customer", "booking__address", "booking__rework_source", "booking__order_item")
            .prefetch_related(Prefetch(
                "booking__worker_earnings", queryset=_job_earnings(profile).filter(extra_work__isnull=True),
                to_attr="base_pay",
            ))
        )
        if status_param:
            query = query.filter(booking__status=status_param)
        query = query.order_by("-booking__scheduled_at", "-booking__created_at")

        results = []
        for assign in query:
            booking = assign.booking
            if booking.visit_overdue:
                continue
            earning = next(iter(booking.base_pay), None)
            worker_payout = _earning_parts(earning).get("payout_before_offsets")
            payment_label = (
                "No-charge service recovery"
                if getattr(booking, "rework_source", None) is not None
                else _worker_payment_label(booking)
            )
            contact_access = worker_contact_access(assign)
            latest_start_exception = assign.start_otp_exceptions.order_by("-created_at").first()
            results.append({
                "id": assign.id,
                "booking_id": booking.id,
                "status": booking.status,
                "service_title": booking.service.title,
                "customer_name": booking.customer.name or "AIRway Customer",
            "customer_reputation": customer_reputation_summary(booking.customer),
                "address": booking.address.full_address if contact_access["address_available"] else None,
                "scheduled_at": booking.scheduled_at.isoformat() if booking.scheduled_at else "",
                "drop_scheduled_at": booking.drop_scheduled_at.isoformat() if booking.drop_scheduled_at else None,
                "amount": float(worker_payout or 0),
                "worker_payout": str(worker_payout) if worker_payout is not None else None,
                "eligible_reward_jobs": reward_preview(booking) if worker_payout is not None else 0,
                "payment_label": payment_label,
                "recurring_visit": (
                    {
                        "plan_id": booking.recurring_wash_visit.plan_id,
                        "visit_id": booking.recurring_wash_visit.pk,
                        "visit_number": booking.recurring_wash_visit.visit_number,
                        "status": booking.recurring_wash_visit.status,
                        "prepaid_amount": str(booking.recurring_wash_visit.prepaid_amount),
                    }
                    if hasattr(booking, "recurring_wash_visit") else None
                ),
                "worker_notes": booking.worker_notes or None,
                "assigned_at": assign.assigned_at.isoformat() if assign.assigned_at else None,
                "arrived_at": assign.arrived_at.isoformat() if assign.arrived_at else None,
                "started_at": assign.started_at.isoformat() if assign.started_at else None,
                "start_otp_exception_status": latest_start_exception.status if latest_start_exception else None,
                "contact_available_at": contact_access["contact_available_at"].isoformat() if contact_access["contact_available_at"] else None,
                "customer_contact_available": contact_access["phone_available"],
            })
        # Only the history list asks for closed assignments. Keep contact/OTP data private.
        if request.query_params.get("include_cancelled") == "1" and status_param in (None, "cancelled"):
            closed = WorkerEarning.objects.filter(
                worker=profile, cancelled_assignment_id__isnull=False, booking__status=Booking.Status.CANCELLED,
            ).select_related("booking__service").order_by("-booking__cancelled_at")
            for row in closed:
                results.append({
                    "id": row.cancelled_assignment_id, "booking_id": row.booking_id,
                    "service_title": row.booking.service.title, "status": Booking.Status.CANCELLED,
                    "cancelled_at": row.booking.cancelled_at, "scheduled_at": row.booking.scheduled_at,
                    "arrived_at": row.cancelled_arrival_at, "worker_payout": str(row.gross_amount),
                    "travel_review": row.status == WorkerEarning.Status.ON_HOLD,
                })
        return Response(results)


class WorkerJobEvidenceView(APIView):
    """Append private before/after photos to the assigned worker's active job."""

    permission_classes = [IsAuthenticated]
    parser_classes = [MultiPartParser, FormParser]

    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        if booking.status != Booking.Status.IN_PROGRESS:
            return Response({"detail": "Work evidence can be added only while the job is in progress."}, status=status.HTTP_400_BAD_REQUEST)

        stage = str(request.data.get("stage", "")).strip().lower()
        if stage not in (BookingWorkEvidence.Stage.BEFORE, BookingWorkEvidence.Stage.AFTER):
            return Response({"stage": ["Choose before or after."]}, status=status.HTTP_400_BAD_REQUEST)
        if str(request.data.get("capture_source", "")).strip().lower() != "camera":
            return Response(
                {"capture_source": ["Work evidence must be captured using the AIRway in-app camera."]},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if stage == BookingWorkEvidence.Stage.AFTER and (
            booking.booking_mode == Booking.BookingMode.INSPECTION
            or booking.service.pricing_type == Service.PricingType.QUOTE
        ) and not booking.quotes.filter(status=BookingQuote.Status.ACCEPTED).exists():
            return Response({"detail": "The customer must approve the estimate before after-work evidence can be submitted."}, status=status.HTTP_409_CONFLICT)
        if booking.work_evidence.filter(stage=stage).count() >= 10:
            return Response({"detail": "A maximum of 10 photos is allowed for each work stage."}, status=status.HTTP_400_BAD_REQUEST)

        photo = request.FILES.get("photo")
        if photo is None:
            return Response({"detail": "Choose a photo to upload."}, status=status.HTTP_400_BAD_REQUEST)
        if photo.size > 5 * 1024 * 1024:
            return Response({"detail": "Photo must be 5 MB or smaller."}, status=status.HTTP_400_BAD_REQUEST)
        if photo.content_type not in ("image/jpeg", "image/png", "image/webp"):
            return Response({"detail": "Upload a JPG, PNG or WEBP image."}, status=status.HTTP_400_BAD_REQUEST)
        try:
            from PIL import Image
            image = Image.open(photo)
            width, height = image.size
            image_format = image.format
            image.verify()
            if image_format not in ("JPEG", "PNG", "WEBP"):
                raise ValueError("Unsupported image format")
        except Exception:
            return Response({"detail": "The uploaded file is not a valid supported image."}, status=status.HTTP_400_BAD_REQUEST)
        finally:
            photo.seek(0)
        if width > 6000 or height > 6000:
            return Response({"detail": "Image dimensions must not exceed 6000 × 6000 pixels."}, status=status.HTTP_400_BAD_REQUEST)

        extension = {"JPEG": ".jpg", "PNG": ".png", "WEBP": ".webp"}[image_format]
        storage = FileSystemStorage(location=settings.PRIVATE_UPLOAD_ROOT)
        image_path = storage.save(
            f"booking_work_evidence/booking_{booking.id}/{stage}/{uuid.uuid4().hex}{extension}",
            photo,
        )
        note = str(request.data.get("note", "")).strip()
        if len(note) > 500:
            storage.delete(image_path)
            return Response({"note": ["Note must not exceed 500 characters."]}, status=status.HTTP_400_BAD_REQUEST)
        evidence = BookingWorkEvidence.objects.create(
            booking=booking,
            worker=profile,
            stage=stage,
            image_path=image_path,
            note=note,
        )
        photo_url = request.build_absolute_uri(
            f"/api/v1/bookings/work-evidence/{evidence.id}/photo/"
        )
        return Response({
            "id": evidence.id,
            "stage": evidence.stage,
            "note": evidence.note,
            "photo_url": photo_url,
            "created_at": evidence.created_at.isoformat(),
        }, status=status.HTTP_201_CREATED)


class WorkerJobQuoteView(APIView):
    """Create a customer quote exclusively from AIRway-configured inspection rates."""
    permission_classes = [IsAuthenticated]

    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        if booking.booking_mode != Booking.BookingMode.INSPECTION and booking.service.pricing_type != Service.PricingType.QUOTE:
            return Response({"detail": "A quote is available only for inspection/quote-based services."}, status=status.HTTP_400_BAD_REQUEST)
        if booking.status != Booking.Status.IN_PROGRESS:
            return Response({"detail": "Start the assigned inspection job before preparing its estimate."}, status=status.HTTP_400_BAD_REQUEST)
        if BookingQuote.objects.filter(booking=booking, status=BookingQuote.Status.ACCEPTED).exists():
            return Response({"detail": "The customer has already accepted an estimate."}, status=status.HTTP_409_CONFLICT)
        now = timezone.now()
        BookingQuote.objects.filter(
            booking=booking, status__in=(BookingQuote.Status.PENDING_ADMIN, BookingQuote.Status.PENDING_CUSTOMER),
            expires_at__lte=now,
        ).update(status=BookingQuote.Status.REJECTED, customer_response_note="Quote expired before customer response.", responded_at=now)
        if BookingQuote.objects.filter(booking=booking, status__in=(BookingQuote.Status.PENDING_ADMIN, BookingQuote.Status.PENDING_CUSTOMER)).exists():
            return Response({"detail": "An estimate is already waiting for the customer."}, status=status.HTTP_409_CONFLICT)
        rows = request.data.get("items")
        if not isinstance(rows, list) or not rows or len(rows) > 50:
            return Response({"items": ["Select between 1 and 50 configured repair items."]}, status=status.HTTP_400_BAD_REQUEST)
        from decimal import Decimal, ROUND_HALF_UP
        rate_ids, quantities = [], {}
        for index, row in enumerate(rows):
            if not isinstance(row, dict):
                return Response({"items": [f"Item {index + 1} must be an object."]}, status=status.HTTP_400_BAD_REQUEST)
            try:
                rate_id, quantity = int(row.get("rate_id")), int(row.get("quantity", 1))
            except (TypeError, ValueError):
                return Response({"items": [f"Item {index + 1} needs a valid configured rate and quantity."]}, status=status.HTTP_400_BAD_REQUEST)
            if rate_id <= 0 or quantity < 1 or quantity > 100:
                return Response({"items": [f"Item {index + 1} has an invalid rate or quantity."]}, status=status.HTTP_400_BAD_REQUEST)
            if rate_id in quantities:
                return Response({"items": ["Select each repair item once and change its quantity."]}, status=status.HTTP_400_BAD_REQUEST)
            rate_ids.append(rate_id)
            quantities[rate_id] = quantity
        rates = list(ServiceInspectionRate.objects.filter(pk__in=rate_ids, service=booking.service, is_active=True))
        if len(rates) != len(rate_ids):
            return Response({"items": ["One or more selected repair items are invalid. Refresh the inspection options and try again."]}, status=status.HTTP_400_BAD_REQUEST)
        totals = {"labour": Decimal("0.00"), "material": Decimal("0.00"), "other": Decimal("0.00")}
        payout_total = Decimal("0.00")
        clean_rows = []
        for rate in sorted(rates, key=lambda item: (item.sort_order, item.pk)):
            quantity = quantities[rate.pk]
            line_total = (rate.customer_price * quantity).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
            line_payout = (rate.worker_payout * quantity).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
            totals[rate.rate_type] += line_total
            payout_total += line_payout
            clean_rows.append({
                "rate_id": rate.pk, "type": rate.rate_type, "description": rate.title,
                "detail": rate.description, "quantity": str(quantity),
                "unit_price": str(rate.customer_price), "line_total": str(line_total),
                "worker_payout": str(rate.worker_payout), "worker_payout_total": str(line_payout),
            })
        subtotal = sum(totals.values(), Decimal("0.00"))
        if subtotal <= 0:
            return Response({"items": ["The estimate total must be greater than zero."]}, status=status.HTTP_400_BAD_REQUEST)
        tax_rate = Decimal(str(booking.service.tax_rate))
        tax = (subtotal * tax_rate / Decimal("100")).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
        total = subtotal + tax
        notes = str(request.data.get("notes", "")).strip()
        if len(notes) > 2000:
            return Response({"notes": ["Notes must not exceed 2000 characters."]}, status=status.HTTP_400_BAD_REQUEST)
        with transaction.atomic():
            locked_booking = Booking.objects.select_for_update().get(pk=booking.pk)
            latest = BookingQuote.objects.select_for_update().filter(booking=locked_booking).order_by("-version").first()
            if latest and latest.status in (BookingQuote.Status.PENDING_ADMIN, BookingQuote.Status.PENDING_CUSTOMER):
                return Response({"detail": "An estimate is already waiting for the customer."}, status=status.HTTP_409_CONFLICT)
            if latest and latest.status == BookingQuote.Status.ACCEPTED:
                return Response({"detail": "The customer has already accepted an estimate."}, status=status.HTTP_409_CONFLICT)
            quote = BookingQuote.objects.create(
                booking=locked_booking, worker=profile, version=(latest.version + 1) if latest else 1,
                line_items=clean_rows, labour_amount=totals["labour"], material_amount=totals["material"],
                other_amount=totals["other"], tax_amount=tax, total_amount=total,
                worker_payout_amount=payout_total, notes=notes,
                status=BookingQuote.Status.PENDING_CUSTOMER,
                expires_at=timezone.now() + timedelta(hours=24),
            )
            Notification.objects.create(
                user=locked_booking.customer, type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                title="Inspection estimate ready",
                body=f"Your {locked_booking.service.title} estimate of ₹{total:.2f} is ready. Review it in AIRway.",
                channel=Notification.Channel.IN_APP,
                data={"booking_id": locked_booking.pk, "quote_id": quote.pk, "purpose": "booking_quote"},
            )
        return Response({
            "id": quote.id, "version": quote.version, "status": quote.status,
            "line_items": quote.line_items, "labour_amount": str(quote.labour_amount),
            "material_amount": str(quote.material_amount), "other_amount": str(quote.other_amount),
            "tax_amount": str(quote.tax_amount), "total_amount": str(quote.total_amount),
            "worker_payout_amount": str(quote.worker_payout_amount), "notes": quote.notes,
            "expires_at": quote.expires_at.isoformat(),
        }, status=status.HTTP_201_CREATED)


class WorkerJobStartRepairView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        quote = BookingQuote.objects.select_for_update().filter(booking=booking, status=BookingQuote.Status.ACCEPTED).order_by("-version").first()
        if quote is None:
            return Response({"detail": "The customer must accept the repair estimate first."}, status=status.HTTP_409_CONFLICT)
        order_item = OrderItem.objects.filter(booking=booking).select_related("order").first()
        if order_item is None:
            return Response({"detail": "This repair is not linked to a staged payment order."}, status=status.HTTP_409_CONFLICT)
        from apps.payments.stage_rules import repair_is_paid
        paid = repair_is_paid(order_item)
        if not paid:
            return Response({"detail": "Wait until the customer's remaining repair payment is confirmed."}, status=status.HTTP_409_CONFLICT)
        if quote.repair_started_at is None:
            quote.repair_started_at = timezone.now()
            quote.save(update_fields=["repair_started_at", "updated_at"])
        return Response({"detail": "Payment confirmed. You can proceed with the approved repair.", "repair_started_at": quote.repair_started_at.isoformat()})


class WorkerJobDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        try:
            assign = BookingAssignment.objects.select_related(
                "booking__service", "booking__customer", "booking__address", "booking__rework_source__dispute",
            ).get(pk=job_id, worker=profile)
        except BookingAssignment.DoesNotExist:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        booking = assign.booking
        if booking.visit_overdue:
            return Response({"detail": "This appointment is under AIRway review."}, status=409)
        job_pay = list(_job_earnings(profile).filter(booking=booking))
        earning = next((row for row in job_pay if not row.extra_work_id), None)
        parts = _earning_parts(earning)
        worker_payout = parts.get("payout_before_offsets")
        contact_access = worker_contact_access(assign)
        contact_available_at = contact_access["contact_available_at"]
        customer_contact_available = contact_access["phone_available"]
        address_available = contact_access["address_available"]
        payment_label = (
            "No-charge service recovery"
            if getattr(booking, "rework_source", None) is not None
            else _worker_payment_label(booking)
        )
        from apps.payments.cash_receipts import worker_cash_state
        rework_proposal = getattr(booking, "rework_source", None)
        rework_case_data = None
        if rework_proposal is not None:
            dispute = rework_proposal.dispute
            rework_case_data = {
                "category": dispute.category,
                "description": dispute.description,
                "resolution_note": dispute.resolution_note,
                "status_history": [
                    {
                        "from_status": item.from_status,
                        "to_status": item.to_status,
                        "note": item.note,
                        "created_at": item.created_at,
                    }
                    for item in dispute.status_history.order_by("created_at", "pk")
                ],
                "evidence_files": [
                    {
                        "id": evidence.pk,
                        "original_name": evidence.original_name,
                        "note": evidence.note,
                        "photo_url": request.build_absolute_uri(
                            f"/api/v1/bookings/dispute-evidence/{evidence.pk}/photo/"
                        ),
                    }
                    for evidence in dispute.evidence.all()
                ],
            }
        extra_work_data = [
            {
                "id": proposal.pk,
                "reason": proposal.reason,
                "line_items": proposal.line_items,
                "subtotal": str(proposal.subtotal),
                "tax_amount": str(proposal.tax_amount),
                "worker_payout_amount": str(proposal.worker_payout_amount) if proposal.worker_payout_amount is not None else None,
                "total_amount": str(proposal.total_amount),
                "additional_duration_minutes": proposal.additional_duration_minutes,
                "status": (
                    "expired"
                    if proposal.status == "pending_customer"
                    and proposal.expires_at and proposal.expires_at <= timezone.now()
                    else proposal.status
                ),
                "payment_choice": proposal.payment_choice,
                "payment_status": proposal.payment_status,
                "customer_response_note": proposal.customer_response_note,
                "created_at": proposal.created_at.isoformat(),
                "expires_at": proposal.expires_at.isoformat() if proposal.expires_at else None,
                "responded_at": proposal.responded_at.isoformat() if proposal.responded_at else None,
            }
            for proposal in booking.extra_work_requests.order_by("-created_at")
        ]
        latest_quote = booking.quotes.select_related("worker__user").order_by("-version").first()
        inspection_options = [
            {"id": rate.pk, "code": rate.code, "title": rate.title, "description": rate.description, "type": rate.rate_type, "customer_price": str(rate.customer_price)}
            for rate in booking.service.inspection_rates.filter(is_active=True).order_by("sort_order", "title")
        ]
        quote_data = None
        if latest_quote:
            from apps.payments.stage_rules import repair_is_paid
            quote_order_item = OrderItem.objects.filter(booking=booking).select_related("order").first()
            quote_payment_paid = repair_is_paid(quote_order_item)
            quote_data = {
                "id": latest_quote.id,
                "version": latest_quote.version,
                "status": (
                    "expired"
                    if latest_quote.status == BookingQuote.Status.PENDING_CUSTOMER
                    and latest_quote.expires_at and latest_quote.expires_at <= timezone.now()
                    else latest_quote.status
                ),
                "line_items": latest_quote.line_items,
                "worker_payout_amount": str(latest_quote.worker_payout_amount) if latest_quote.worker_payout_amount is not None else None,
                "repair_started_at": latest_quote.repair_started_at.isoformat() if latest_quote.repair_started_at else None,
                "repair_payment_status": "paid" if quote_payment_paid else "pending",
                "labour_amount": str(latest_quote.labour_amount),
                "material_amount": str(latest_quote.material_amount),
                "other_amount": str(latest_quote.other_amount),
                "tax_amount": str(latest_quote.tax_amount),
                "total_amount": str(latest_quote.total_amount),
                "notes": latest_quote.notes,
                "customer_response_note": latest_quote.customer_response_note,
                "expires_at": latest_quote.expires_at.isoformat() if latest_quote.expires_at else None,
                "responded_at": latest_quote.responded_at.isoformat() if latest_quote.responded_at else None,
            }
        recurring_visit = getattr(booking, "recurring_wash_visit", None)
        recurring_visit_data = (
            {
                "plan_id": recurring_visit.plan_id,
                "visit_id": recurring_visit.pk,
                "visit_number": recurring_visit.visit_number,
                "status": recurring_visit.status,
                "prepaid_amount": str(recurring_visit.prepaid_amount),
            }
            if recurring_visit else None
        )
        customer_answers = dict(booking.customer_answers or {})
        customer_answers.pop("_airway_repeat_booking_id", None)
        has_issue_photo = bool(customer_answers.pop("_airway_issue_photo", None))
        form_photo_paths = customer_answers.pop("_airway_form_photos", {})
        if booking.service.requires_female_worker:
            customer_answers["professional_preference"] = "female"
        if not customer_contact_available:
            if rework_case_data:
                rework_case_data["description"] = mask_personal_contact_details(rework_case_data.get("description"))
                rework_case_data["resolution_note"] = mask_personal_contact_details(rework_case_data.get("resolution_note"))
                for history_row in rework_case_data.get("status_history", []):
                    history_row["note"] = mask_personal_contact_details(history_row.get("note"))
                for evidence_row in rework_case_data.get("evidence_files", []):
                    evidence_row["note"] = mask_personal_contact_details(evidence_row.get("note"))
            for proposal_row in extra_work_data:
                proposal_row["customer_response_note"] = mask_personal_contact_details(
                    proposal_row.get("customer_response_note")
                )
            if quote_data:
                quote_data["customer_response_note"] = mask_personal_contact_details(
                    quote_data.get("customer_response_note")
                )

        return Response({
            "id": assign.id,
"booking_id": booking.id,
            "status": booking.status,
            "booking_mode": booking.booking_mode,
            "pricing_type": booking.service.pricing_type,
            "quote": quote_data,
            "inspection_options": inspection_options,
            "extra_work_requests": extra_work_data,
            "can_submit_quote": (
                booking.status == Booking.Status.IN_PROGRESS
                and (booking.booking_mode == Booking.BookingMode.INSPECTION or booking.service.pricing_type == Service.PricingType.QUOTE)
                and not booking.quotes.filter(status=BookingQuote.Status.ACCEPTED).exists()
                and not booking.quotes.filter(
                    status=BookingQuote.Status.PENDING_CUSTOMER,
                    expires_at__gt=timezone.now(),
                ).exists()
            ),
            "service_title": booking.service.title,
            "required_materials": booking.service.material_requirements or [],
            "customer_name": booking.customer.name or "AIRway Customer",
            "customer_contact_available": customer_contact_available,
            "customer_contact_available_at": contact_available_at.isoformat() if contact_available_at else None,
            "customer_phone": booking.customer.phone if customer_contact_available else None,
            "address": booking.address.full_address if address_available else None,
            "address_latitude": str(booking.address.latitude) if address_available and booking.address.latitude is not None else None,
            "address_longitude": str(booking.address.longitude) if address_available and booking.address.longitude is not None else None,
            "scheduled_at": booking.scheduled_at.isoformat() if booking.scheduled_at else "",
            "drop_scheduled_at": booking.drop_scheduled_at.isoformat() if booking.drop_scheduled_at else None,
            "amount": float(worker_payout or 0),
            "worker_payout": str(worker_payout) if worker_payout is not None else None,
            "payment_label": payment_label,
            "eligible_reward_jobs": reward_preview(booking) if worker_payout is not None else 0,
            "earning_breakdown": parts,
            "extra_earnings": [_earning_parts(row) for row in job_pay if row.extra_work_id],
            "cash_collection": worker_cash_state(booking, profile.pk) if not rework_proposal else {},
            "rework_case": rework_case_data,
            "recurring_visit": recurring_visit_data,
            "variant_title": booking.variant.title if booking.variant_id else None,
            "service_unit_label": booking.service.unit_label,
            "quantity": (
                booking.order_item.quantity
                if hasattr(booking, "order_item")
                else int((booking.pricing_snapshot or {}).get("quantity", 1))
            ),
            "customer_answers": customer_answers if customer_contact_available else mask_personal_contact_details(customer_answers),
            "issue_photo_url": (
                request.build_absolute_uri(f"/api/v1/bookings/issue-photos/{booking.id}/")
                if has_issue_photo else None
            ),
            "notes": (
                (booking.appointment_group.customer_message if booking.appointment_group_id else booking.notes)
                if customer_contact_available
                else mask_personal_contact_details(
                    booking.appointment_group.customer_message if booking.appointment_group_id else booking.notes
                )
            ),
            "appointment_group_id": booking.appointment_group_id,
            "worker_notes": booking.worker_notes,
            "addons": [
                {
                    "title": row.addon.title,
                    "quantity": row.quantity,
                    "total_price": str(row.total_price),
                }
                for row in booking.booking_addons.select_related("addon").all()
            ],
            "form_responses": [
                {
                    "key": fr.form_field.key,
                    "label": fr.form_field.label,
                    "value": "Photo attached" if fr.form_field.field_type == "photo" and form_photo_paths.get(fr.form_field.key) else (fr.value if customer_contact_available else mask_personal_contact_details(fr.value)),
                    "photo_url": (
                        request.build_absolute_uri(
                            f"/api/v1/bookings/issue-photos/{booking.id}/?field_key={fr.form_field.key}"
                        )
                        if fr.form_field.field_type == "photo" and form_photo_paths.get(fr.form_field.key)
                        else None
                    ),
                }
                for fr in booking.form_responses.select_related("form_field").all()
            ],
            "work_evidence": [
                {
                    "id": evidence.id,
                    "stage": evidence.stage,
                    "note": evidence.note,
                    "photo_url": request.build_absolute_uri(
                        f"/api/v1/bookings/work-evidence/{evidence.id}/photo/"
                    ),
                    "created_at": evidence.created_at.isoformat(),
                }
                for evidence in booking.work_evidence.select_related("worker").all()
            ],
            "assignment": {
                "assigned_at": assign.assigned_at.isoformat() if assign.assigned_at else None,
                "accepted_at": assign.accepted_at.isoformat() if assign.accepted_at else None,
                "started_at": assign.started_at.isoformat() if assign.started_at else None,
                "arrived_at": assign.arrived_at.isoformat() if assign.arrived_at else None,
                "completed_at": assign.completed_at.isoformat() if assign.completed_at else None,
                "location_sharing_enabled": bool(assign.location_sharing_enabled),
            },
        })


def _get_assignment_and_booking(job_id, profile):
    try:
        assign = BookingAssignment.objects.select_related("booking").get(pk=job_id, worker=profile)
        booking = assign.booking
        if booking.visit_overdue:
            return None, None
        return assign, booking
    except BookingAssignment.DoesNotExist:
        return None, None


class WorkerJobLocationSharingView(APIView):
    """Let the assigned worker explicitly enable or disable customer-visible GPS."""

    permission_classes = [IsAuthenticated]

    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Only approved workers can share job location."}, status=status.HTTP_403_FORBIDDEN)
        if not assignment.accepted_at or booking.status not in (
            Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS,
        ):
            return Response({"detail": "Location sharing is available only for an accepted active job."}, status=status.HTTP_409_CONFLICT)

        enabled = request.data.get("enabled")
        if not isinstance(enabled, bool):
            return Response({"enabled": ["Provide true or false."]}, status=status.HTTP_400_BAD_REQUEST)

        sharing_assignments = [assignment]
        if booking.appointment_group_id:
            sharing_assignments = list(
                BookingAssignment.objects.filter(
                    booking__appointment_group_id=booking.appointment_group_id,
                    worker=profile,
                )
            )
        update_fields = ["location_sharing_enabled", "updated_at"]
        if not enabled:
            update_fields += [
                "live_latitude", "live_longitude",
                "live_accuracy_m", "live_location_updated_at",
            ]
        for row in sharing_assignments:
            row.location_sharing_enabled = enabled
            if not enabled:
                row.live_latitude = None
                row.live_longitude = None
                row.live_accuracy_m = None
                row.live_location_updated_at = None
            row.save(update_fields=update_fields)
        assignment.refresh_from_db()
        return Response({
            "location_sharing_enabled": assignment.location_sharing_enabled,
            "customer_visibility_starts_at": (
                (booking.scheduled_at - timedelta(minutes=30)).isoformat()
            ),
        })


class WorkerJobLocationUpdateView(APIView):
    """Accept foreground GPS only from the worker currently assigned to an active job."""

    permission_classes = [IsAuthenticated]

    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Only approved workers can share job location."}, status=status.HTTP_403_FORBIDDEN)
        if not assignment.accepted_at:
            return Response({"detail": "Accept this job before sharing your location."}, status=status.HTTP_409_CONFLICT)
        if booking.status not in (Booking.Status.ASSIGNED, Booking.Status.IN_PROGRESS):
            return Response({"detail": "Location sharing is available only for active assigned jobs."}, status=status.HTTP_409_CONFLICT)
        if not assignment.location_sharing_enabled:
            return Response({"detail": "Enable live location sharing before sending GPS updates."}, status=status.HTTP_403_FORBIDDEN)
        now = timezone.now()
        if now < booking.scheduled_at - timedelta(minutes=30):
            return Response({"detail": "Customer-visible live location becomes available 30 minutes before the appointment."}, status=status.HTTP_409_CONFLICT)

        try:
            latitude = Decimal(str(request.data.get("latitude")))
            longitude = Decimal(str(request.data.get("longitude")))
            accuracy_raw = request.data.get("accuracy_m")
            accuracy = Decimal(str(accuracy_raw)) if accuracy_raw not in (None, "") else None
            if (
                not latitude.is_finite()
                or not longitude.is_finite()
                or not (Decimal("-90") <= latitude <= Decimal("90"))
                or not (Decimal("-180") <= longitude <= Decimal("180"))
            ):
                raise ValueError
            if accuracy is not None and (
                not accuracy.is_finite() or accuracy < 0 or accuracy > Decimal("1000")
            ):
                raise ValueError
        except (TypeError, ValueError, ArithmeticError):
            return Response(
                {"detail": "Provide valid latitude and longitude, and accuracy between 0 and 1000 metres."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        location_assignments = [assignment]
        if booking.appointment_group_id:
            location_assignments = list(
                BookingAssignment.objects.filter(
                    booking__appointment_group_id=booking.appointment_group_id,
                    worker=profile,
                )
            )
        for row in location_assignments:
            row.live_latitude = latitude
            row.live_longitude = longitude
            row.live_accuracy_m = accuracy
            row.live_location_updated_at = now
            row.save(update_fields=[
                "live_latitude", "live_longitude", "live_accuracy_m",
                "live_location_updated_at", "updated_at",
            ])
        return Response({
            "accepted": True,
            "location_updated_at": now.isoformat(),
        })


class WorkerJobAcceptView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, job_id):
        # Older clients also expose an acceptance route for a pre-assigned job.
        assign = BookingAssignment.objects.select_for_update().select_related("booking").filter(
            pk=job_id, worker__user=request.user,
        ).first()
        booking = assign.booking if assign else None
        if not booking:
            return Response(
                {"detail": "Job not found."},
                status=status.HTTP_404_NOT_FOUND,
            )

        if booking.status != Booking.Status.ASSIGNED:
            return Response(
                {"detail": "Job must be assigned before accepting."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if not assign.accepted_at and booking.scheduled_at <= timezone.now():
            return Response({"detail": "The acceptance window has closed."}, status=409)
        if assign.accepted_at:
            return Response({"detail": "Job already accepted.", "status": booking.status})
        from apps.bookings.dispatcher import DispatcherService
        profile = WorkerProfile.objects.select_for_update().get(pk=assign.worker_id)
        if not profile.is_online or profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Go online with an approved profile to accept."}, status=409)
        if profile.pk not in DispatcherService.appointment_worker_ids([booking], booking.scheduled_at):
            return Response({"detail": "This visit is no longer available for your location or schedule."}, status=409)
        assign.accepted_at = timezone.now()
        assign.save(update_fields=["accepted_at"])

        return Response({"detail": "Job accepted.", "status": booking.status})

class WorkerJobRejectView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        assign, booking = _get_assignment_and_booking(job_id, profile)
        if not booking:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        # Use the order -> booking -> assignment order used by customer cancellation.
        parent_id = OrderItem.objects.filter(booking=booking).values_list("order_id", flat=True).first()
        if parent_id:
            Order.objects.select_for_update().get(pk=parent_id)
        booking = Booking.objects.select_for_update(of=("self",)).get(pk=booking.pk)
        assign = BookingAssignment.objects.select_for_update().filter(
            pk=assign.pk, worker=profile, booking=booking,
        ).first()
        if not assign:
            return Response({"detail": "This assignment changed. Refresh your jobs."}, status=409)
        if booking.status in (Booking.Status.COMPLETED, Booking.Status.CANCELLED):
            return Response({"detail": "Job already completed or cancelled."}, status=status.HTTP_400_BAD_REQUEST)
        if booking.status != Booking.Status.ASSIGNED:
            return Response({"detail": "Job must be assigned to be rejected."}, status=status.HTTP_400_BAD_REQUEST)
        if booking.scheduled_at <= timezone.now():
            return Response({"detail": "The appointment time has passed. Contact AIRway for review."}, status=409)
        reason = str(request.data.get("reason", "")).strip()[:500]
        old = booking.status
        booking.status = Booking.Status.CANCELLED
        booking.cancellation_reason = reason
        booking.cancelled_by = request.user
        booking.cancelled_at = timezone.now()
        booking.save(update_fields=["status", "cancellation_reason", "cancelled_by", "cancelled_at"])
        assign.delete()
        WorkerOffer.objects.filter(
            booking=booking,
            status__in=(WorkerOffer.Status.PENDING, WorkerOffer.Status.ACCEPTED),
        ).update(status=WorkerOffer.Status.WITHDRAWN, responded_at=timezone.now())
        BookingStatusHistory.objects.create(
            booking=booking, from_status=old, to_status=Booking.Status.CANCELLED,
            changed_by=request.user, note=f"Worker rejected. AIRway unfulfilled; customer refund initiated. Reason: {reason}",
        )
        Notification.objects.create(
            user=booking.customer,
            type=Notification.Type.BOOKING_CANCELLED,
            title="Your professional could not take this service",
            body="The assigned professional declined the job. AIRway has cancelled this service. Check your order for the refund status.",
            channel=Notification.Channel.IN_APP,
            data={"booking_id": booking.pk, "purpose": "worker_rejection_refund"},
        )
        from apps.bookings.follow_up import queue_refund
        queue_refund(booking, platform=True)
        transaction.on_commit(
            lambda booking_id=booking.pk: _refund_worker_rejected_booking(booking_id), robust=True,
        )
        order_item = getattr(booking, "order_item", None)
        if order_item:
            order = Order.objects.select_for_update().get(pk=order_item.order_id)
            active_remaining = order.items.exclude(
                booking__status=Booking.Status.CANCELLED
            ).exists()
            order.status = (
                Order.Status.PARTIALLY_CANCELLED
                if active_remaining else Order.Status.CANCELLED
            )
            order.save(update_fields=["status", "updated_at"])
            if active_remaining:
                from apps.bookings.dispatcher import DispatcherService
                transaction.on_commit(
                    lambda order_id=order.pk: DispatcherService.dispatch_order(
                        Order.objects.get(pk=order_id)
                    ), robust=True,
                )
        rework_proposal = getattr(booking, "rework_source", None)
        if rework_proposal is not None and rework_proposal.status == "accepted":
            rework_proposal.status = "expired"
            rework_proposal.responded_at = timezone.now()
            rework_proposal.save(update_fields=["status", "responded_at", "updated_at"])
            Notification.objects.create(
                user=booking.customer,
                type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                title="Recovery appointment needs rescheduling",
                body="The assigned professional could not take the recovery appointment. AIRway support will arrange another time.",
                channel=Notification.Channel.IN_APP,
                data={"booking_id": booking.pk, "dispute_id": rework_proposal.dispute_id},
            )
            Notification.objects.create(
                user=rework_proposal.created_by,
                type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                title="Recovery assignment declined",
                body=f"The assigned professional declined recovery booking #{booking.pk}. Please issue a new proposal.",
                channel=Notification.Channel.IN_APP,
                data={"booking_id": booking.pk, "dispute_id": rework_proposal.dispute_id},
            )
        return Response({"detail": "Job rejected.", "status": booking.status})


class WorkerJobArrivalView(APIView):
    """Record the assigned worker's arrival without starting the service."""

    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Only approved workers can record arrival."}, status=status.HTTP_403_FORBIDDEN)

        if booking.appointment_group_id:
            group_ref = AppointmentGroup.objects.get(pk=booking.appointment_group_id)
            Order.objects.select_for_update().get(pk=group_ref.order_id)
            group = AppointmentGroup.objects.select_for_update().get(pk=group_ref.pk)
            bookings = list(
                Booking.objects.select_for_update(of=("self",))
                .filter(appointment_group=group)
                .exclude(status=Booking.Status.CANCELLED)
                .order_by("pk")
            )
            assignments = list(
                BookingAssignment.objects.select_for_update()
                .filter(booking__in=bookings)
                .select_related("booking")
            )
            if len(assignments) != len(bookings) or any(
                row.worker_id != profile.pk or not row.accepted_at
                for row in assignments
            ):
                return Response(
                    {"detail": "Every active service in this appointment must be accepted by you before recording arrival."},
                    status=status.HTTP_409_CONFLICT,
                )
        else:
            booking = Booking.objects.select_for_update(of=("self",)).get(pk=booking.pk)
            assignment = BookingAssignment.objects.select_for_update().get(pk=assignment.pk)
            bookings, assignments = [booking], [assignment]

        if any(row.status not in (Booking.Status.ASSIGNED, Booking.Status.CONFIRMED) for row in bookings):
            return Response(
                {"detail": "Arrival can only be recorded for an assigned service that has not started or been cancelled."},
                status=status.HTTP_409_CONFLICT,
            )
        if any(not row.accepted_at for row in assignments):
            return Response({"detail": "Accept the job before recording arrival."}, status=status.HTTP_409_CONFLICT)

        latitude_raw = request.data.get("latitude")
        longitude_raw = request.data.get("longitude")
        accuracy_raw = request.data.get("accuracy_m")
        latitude = longitude = accuracy = None
        if (latitude_raw in (None, "")) != (longitude_raw in (None, "")):
            return Response({"detail": "Send both latitude and longitude, or omit both."}, status=status.HTTP_400_BAD_REQUEST)
        if latitude_raw not in (None, ""):
            try:
                latitude = Decimal(str(latitude_raw))
                longitude = Decimal(str(longitude_raw))
                accuracy = Decimal(str(accuracy_raw)) if accuracy_raw not in (None, "") else None
                if (
                    not latitude.is_finite() or not longitude.is_finite()
                    or not (Decimal("-90") <= latitude <= Decimal("90"))
                    or not (Decimal("-180") <= longitude <= Decimal("180"))
                    or (accuracy is not None and (
                        not accuracy.is_finite() or accuracy < 0 or accuracy > Decimal("1000")
                    ))
                ):
                    raise ValueError
            except (TypeError, ValueError, ArithmeticError):
                return Response(
                    {"detail": "Provide valid GPS coordinates and optional accuracy between 0 and 1000 metres."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        now = timezone.now()
        first_arrival = any(row.arrived_at is None for row in assignments)
        for row in assignments:
            if row.arrived_at is None:
                row.arrived_at = now
                row.arrival_latitude = latitude
                row.arrival_longitude = longitude
                row.arrival_accuracy_m = accuracy
                row.save(update_fields=[
                    "arrived_at", "arrival_latitude", "arrival_longitude",
                    "arrival_accuracy_m", "updated_at",
                ])
                BookingStatusHistory.objects.create(
                    booking=row.booking,
                    from_status=row.booking.status,
                    to_status=row.booking.status,
                    changed_by=request.user,
                    note="Worker marked arrival. Service remains not started until customer OTP verification.",
                )

        if first_arrival:
            from apps.bookings.visit_codes import visit_changed
            visit_changed(booking, "customer_worker_arrived", "Your professional has arrived",
                          "Open AIRway Home for the start code when you are ready.")
            for active_booking in bookings:
                Notification.objects.create(
                    user=active_booking.customer,
                    type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                    title="Your professional has arrived",
                    body="Your AIRway professional has marked arrival. Open your AIRway home screen to issue the 4-digit service-start OTP.",
                    channel=Notification.Channel.IN_APP,
                    data={
                        "purpose": "worker_arrival",
                        "order_id": getattr(getattr(active_booking, "order_item", None), "order_id", None),
                        "booking_id": active_booking.pk,
                        "booking_ids": [row.pk for row in bookings],
                        "appointment_group_id": booking.appointment_group_id,
                        "arrived_at": assignments[0].arrived_at.isoformat(),
                    },
                )
        assignment = next((row for row in assignments if row.booking_id == booking.pk), assignments[0])
        return Response({
            "detail": "Arrival recorded. The service has not started.",
            "arrived_at": assignment.arrived_at.isoformat(),
            "arrival_latitude": str(assignment.arrival_latitude) if assignment.arrival_latitude is not None else None,
            "arrival_longitude": str(assignment.arrival_longitude) if assignment.arrival_longitude is not None else None,
            "status": booking.status,
        })


class WorkerJobStartView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response(
                {"detail": "No worker profile found."},
                status=status.HTTP_404_NOT_FOUND,
            )

        assign, booking = _get_assignment_and_booking(job_id, profile)
        if not booking:
            return Response(
                {"detail": "Job not found."},
                status=status.HTTP_404_NOT_FOUND,
            )
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response(
                {"detail": "Only approved workers can start jobs."},
                status=status.HTTP_403_FORBIDDEN,
            )

        if booking.status == Booking.Status.IN_PROGRESS and assign.started_at:
            return Response({
                "detail": "Service has already started.",
                "status": Booking.Status.IN_PROGRESS,
                "started_at": assign.started_at.isoformat(),
                "already_started": True,
            })
        if booking.status not in (Booking.Status.ASSIGNED, Booking.Status.CONFIRMED):
            return Response(
                {"detail": "Job must be assigned and confirmed before starting."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        order_item = getattr(booking, "order_item", None)
        if order_item and "payment_allocation_v1" in (order_item.order.metadata or {}):
            from apps.payments.models import Payment
            if not Payment.objects.filter(
                order=order_item.order,
                stage=Payment.Stage.ADVANCE,
                appointment_group__isnull=True,
                status=Payment.Status.PAID,
            ).exists():
                return Response(
                    {"detail": "The customer advance payment has not been verified."},
                    status=status.HTTP_409_CONFLICT,
                )

        if not assign.accepted_at:
            return Response(
                {"detail": "Accept the job before starting work."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        from django.contrib.auth.hashers import check_password, make_password
        import secrets
        from apps.notifications.models import Notification

        if booking.appointment_group_id:
            group_ref = AppointmentGroup.objects.get(pk=booking.appointment_group_id)
            Order.objects.select_for_update().get(pk=group_ref.order_id)
            group = AppointmentGroup.objects.select_for_update().get(pk=group_ref.pk)
            group_bookings = list(
                Booking.objects.select_for_update(of=("self",))
                .filter(appointment_group=group)
                .exclude(status=Booking.Status.CANCELLED)
                .order_by("pk")
            )
            group_assignments = list(
                BookingAssignment.objects.select_for_update()
                .filter(booking__in=group_bookings)
                .select_related("booking", "worker__user")
            )
            if len(group_assignments) != len(group_bookings) or any(
                row.worker_id != profile.pk or not row.accepted_at
                for row in group_assignments
            ):
                return Response(
                    {"detail": "Every active service in this appointment must be assigned to and accepted by you."},
                    status=status.HTTP_409_CONFLICT,
                )
            assign = next(
                (row for row in group_assignments if row.booking_id == booking.pk),
                group_assignments[0] if group_assignments else assign,
            )
            booking = next(
                (row for row in group_bookings if row.pk == booking.pk),
                booking,
            )
        else:
            booking = Booking.objects.select_for_update(of=("self",)).get(pk=booking.pk)
            assign = BookingAssignment.objects.select_for_update().get(pk=assign.pk)
            group_bookings = [booking]
            group_assignments = [assign]

        if (
            all(row.status == Booking.Status.IN_PROGRESS for row in group_bookings)
            and all(row.started_at for row in group_assignments)
        ):
            return Response({
                "detail": "Service has already started.",
                "status": Booking.Status.IN_PROGRESS,
                "started_at": assign.started_at.isoformat() if assign.started_at else None,
                "already_started": True,
            })
        if any(row.status not in (Booking.Status.ASSIGNED, Booking.Status.CONFIRMED) for row in group_bookings):
            return Response(
                {"detail": "The appointment state changed. Refresh the job before trying again."},
                status=status.HTTP_409_CONFLICT,
            )

        now = timezone.now()
        otp_state = group_assignments[0]
        submitted_code = str(request.data.get("start_otp", "")).strip()

        if any(not row.arrived_at for row in group_assignments):
            return Response(
                {"detail": "Record worker arrival before starting the service."},
                status=status.HTTP_409_CONFLICT,
            )
        if any(row.start_otp_attempts >= 5 for row in group_assignments):
            return Response(
                {"detail": "Too many incorrect OTP attempts. Ask the customer to issue a fresh OTP."},
                status=status.HTTP_429_TOO_MANY_REQUESTS,
            )
        if any(
            not row.start_otp_hash
            or not row.start_otp_expires_at
            or row.start_otp_expires_at <= now
            for row in group_assignments
        ):
            return Response(
                {"start_otp_required": True, "detail": "The customer must refresh the 4-digit OTP on their AIRway home screen."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if len(submitted_code) != 4 or not submitted_code.isdigit() or not check_password(
            submitted_code, otp_state.start_otp_hash
        ):
            for row in group_assignments:
                row.start_otp_attempts += 1
                if row.start_otp_attempts >= 5:
                    row.start_otp_expires_at = now
                row.save(update_fields=[
                    "start_otp_attempts", "start_otp_expires_at", "updated_at"
                ])
            return Response(
                {"detail": "Incorrect 4-digit service-start OTP.", "attempts_remaining": max(0, 5 - group_assignments[0].start_otp_attempts)},
                status=status.HTTP_400_BAD_REQUEST,
            )

        for row in group_assignments:
            row.start_otp_verified_at = now
            row.save(update_fields=["start_otp_verified_at", "updated_at"])

        first_start = not any(row.started_at for row in group_assignments)
        if first_start:
            from .delay_conflicts import notify_upcoming_booking_conflicts
            notify_upcoming_booking_conflicts(
                worker=profile,
                current_booking=booking,
                now=now,
            )

        for row in group_assignments:
            row.started_at = row.started_at or now
            row.save(update_fields=["started_at", "updated_at"])

        for active_booking in group_bookings:
            if active_booking.status == Booking.Status.IN_PROGRESS:
                continue
            old = active_booking.status
            active_booking.status = Booking.Status.IN_PROGRESS
            active_booking.save(update_fields=["status", "updated_at"])
            BookingStatusHistory.objects.create(
                booking=active_booking,
                from_status=old,
                to_status=Booking.Status.IN_PROGRESS,
                changed_by=request.user,
                note="Worker started the appointment after customer service-start OTP verification.",
            )
            from apps.bookings.models import RecurringWashVisit
            RecurringWashVisit.objects.filter(
                booking=active_booking,
                status=RecurringWashVisit.Status.BOOKED,
            ).update(status=RecurringWashVisit.Status.IN_PROGRESS, updated_at=now)

        from apps.bookings.visit_codes import retire_codes, visit_changed
        from apps.bookings.follow_up import close_dispatch
        close_dispatch([b.pk for b in group_bookings])
        retire_codes(group_bookings, "service_start_otp")
        visit_changed(booking, "customer_visit_started", "Service started",
                      "Follow the visit in your bookings.")
        return Response({
            "detail": "Service-start OTP verified. Appointment started.",
            "status": Booking.Status.IN_PROGRESS,
            "appointment_group_id": booking.appointment_group_id,
            "booking_ids": [row.pk for row in group_bookings],
        })


class WorkerStartOTPExceptionRequestView(APIView):
    """Allow the assigned worker to request, but never approve, a start-OTP exception."""

    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        assignment = (
            BookingAssignment.objects.select_for_update()
            .select_related("booking")
            .filter(pk=job_id, worker=profile)
            .first()
        )
        if assignment is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        booking = assignment.booking
        if (
            profile.status != WorkerProfile.Status.APPROVED
            or not assignment.accepted_at
            or not assignment.arrived_at
            or assignment.started_at
            or booking.status not in (Booking.Status.ASSIGNED, Booking.Status.CONFIRMED)
        ):
            return Response(
                {"detail": "An exception can be requested only by the accepted worker after arrival and before service starts."},
                status=status.HTTP_409_CONFLICT,
            )
        if (
            assignment.start_otp_hash
            and assignment.start_otp_expires_at
            and assignment.start_otp_expires_at > timezone.now()
            and assignment.start_otp_attempts < 5
        ):
            return Response(
                {"detail": "The current customer OTP is still valid. Use it or wait until it expires before requesting an exception."},
                status=status.HTTP_409_CONFLICT,
            )

        reason = str(request.data.get("reason", "")).strip()
        if len(reason) < 20 or len(reason) > 1000:
            return Response(
                {"reason": ["Explain the OTP issue in 20 to 1000 characters."]},
                status=status.HTTP_400_BAD_REQUEST,
            )
        pending = BookingStartOTPException.objects.filter(
            assignment=assignment, status=BookingStartOTPException.Status.PENDING
        ).first()
        if pending:
            return Response(
                {"detail": "An OTP exception request is already waiting for admin review.", "request_id": pending.pk},
                status=status.HTTP_409_CONFLICT,
            )

        exception = BookingStartOTPException.objects.create(
            booking=booking,
            assignment=assignment,
            requested_by=profile,
            reason=reason,
        )
        for admin_user in User.objects.filter(is_staff=True, is_active=True):
            Notification.objects.create(
                user=admin_user,
                type=Notification.Type.SYSTEM_ANNOUNCEMENT,
                title="Service-start OTP exception needs review",
                body=f"Worker {profile.user.name or profile.user.phone} requested an OTP exception for booking #{booking.pk}. Review the reason in AIRway Admin.",
                channel=Notification.Channel.IN_APP,
                data={
                    "purpose": "service_start_otp_exception",
                    "exception_id": exception.pk,
                    "booking_id": booking.pk,
                },
            )
        return Response({
            "id": exception.pk,
            "status": exception.status,
            "detail": "Request sent to AIRway Admin. Service remains not started until an admin approves it.",
        }, status=status.HTTP_201_CREATED)


class WorkerJobCompleteView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        assign, booking = _get_assignment_and_booking(job_id, profile)
        if not booking:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)

        # Keep the worker-facing route, but route completion through the single
        # booking lifecycle implementation that enforces customer OTP checks.
        from apps.bookings.views import BookingViewSet
        return BookingViewSet().complete_job(request, pk=booking.pk)


class WorkerCashReceivedView(APIView):
    """Ask the customer to review cash after OTP completion. No payment is made here."""
    permission_classes = [IsAuthenticated]

    def post(self, request, job_id):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        assignment, booking = _get_assignment_and_booking(job_id, profile)
        if booking is None:
            return Response({"detail": "Job not found."}, status=status.HTTP_404_NOT_FOUND)
        if assignment.worker_id != profile.pk:
            return Response({"detail": "Only the assigned worker can confirm cash collection."}, status=status.HTTP_403_FORBIDDEN)

        from apps.payments.cash_receipts import report_cash

        try:
            return report_cash(assignment, request.data.get("expected_amount"))
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_409_CONFLICT)


class WorkerEarningsView(APIView):
    permission_classes = [IsAuthenticated]

    def _profile(self, request):
        try:
            return request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return None

    def get(self, request):
        profile = self._profile(request)
        if profile is None:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        try:
            offset = int(request.query_params.get("offset", "0"))
            if offset < 0:
                raise ValueError
        except (TypeError, ValueError):
            return Response(
                {"detail": "History offset must be a non-negative whole number."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        from apps.finance.models import CODCashAllocationItem, CODCashRemittance, CODCashRemittanceOffset

        from .earnings import MINIMUM_WORKER_WITHDRAWAL, _worker_has_open_refund_finance_review

        ledger = WorkerEarning.objects.filter(worker=profile).exclude(status=WorkerEarning.Status.CANCELLED).filter(
            ~Q(status=WorkerEarning.Status.PENDING)
            | (Q(booking__assignment__worker=profile) & ~Q(booking__status=Booking.Status.CANCELLED))
        )
        available_rows = Q(status=WorkerEarning.Status.AVAILABLE, net_amount__gt=0)
        held = Q(status=WorkerEarning.Status.ON_HOLD)
        totals = ledger.aggregate(
            reserved=Sum("net_amount", filter=Q(status=WorkerEarning.Status.RESERVED)),
            remainder=Sum("reservation_remainder", filter=Q(status=WorkerEarning.Status.RESERVED)),
            prior_paid=Sum("partial_paid_amount"),
            available=Sum("net_amount", filter=available_rows & Q(
                settlement_batch__isnull=True, withdrawal_request__isnull=True,
            )),
            weekly=Sum("net_amount", filter=available_rows & Q(settlement_batch__isnull=False)),
            on_hold=Sum("net_amount", filter=held),
            unpriced=Count("pk", filter=held & Q(net_amount__isnull=True)),
            pending=Sum("net_amount", filter=Q(status=WorkerEarning.Status.PENDING)),
            on_hold_gross=Sum("gross_amount", filter=Q(status=WorkerEarning.Status.ON_HOLD)),
            paid=Sum("net_amount", filter=Q(status=WorkerEarning.Status.PAID)),
        )
        # A split reservation locks a single service row, not its full value.
        remainder = totals["remainder"] or Decimal("0.00")
        totals["reserved"] = (totals["reserved"] or Decimal("0.00")) - remainder
        totals["available"] = (totals["available"] or Decimal("0.00")) + remainder
        totals["paid"] = (totals["paid"] or Decimal("0.00")) + (totals["prior_paid"] or Decimal("0.00"))
        cod_retained_total = CODCashAllocationItem.objects.filter(
            earning__worker=profile,
        ).aggregate(total=Sum("worker_cash_retained"))["total"] or Decimal("0.00")
        cod_remittance_adjusted_total = CODCashRemittanceOffset.objects.filter(
            allocation__worker=profile,
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        cod_cash_remitted_total = CODCashRemittance.objects.filter(
            allocation__worker=profile,
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        from apps.finance.services import get_worker_cod_remittance_due
        cod_remittance_due_total = get_worker_cod_remittance_due(worker_id=profile.pk)
        # COD cash retained and future earnings offset against older COD dues are
        # already-settled value. Keep both in lifetime totals, never withdrawable.
        settled_cod_value = cod_retained_total + cod_remittance_adjusted_total
        totals["earned"] = settled_cod_value + sum(
            totals[key] or Decimal("0.00") for key in ("available", "weekly", "reserved", "paid")
        )
        # COD cash retained is already in the worker's hands; offsets clear a
        # receivable and are shown separately, not as money paid to the worker.
        bank_paid = totals["paid"] or Decimal("0.00")
        totals["paid"] = bank_paid + cod_retained_total

        limit = 50
        earnings = list(
            ledger.select_related(
                "booking__service", "booking__rework_source", "payment",
                "extra_work", "settlement_batch", "withdrawal_request",
            ).prefetch_related(
                "cod_allocations__allocation__remittance_offsets",
                "cod_allocations__allocation__remittances",
                "cod_remittance_offsets", "recovery_offsets",
            ).order_by("-created_at", "-pk")[offset:offset + limit + 1]
        )
        has_more = len(earnings) > limit
        earnings = earnings[:limit]
        results = []
        for earning in earnings:
            cod_item = next(iter(earning.cod_allocations.all()), None)
            allocation_cod_offset_total = (
                sum(
                    (row.amount for row in cod_item.allocation.remittance_offsets.all()),
                    Decimal("0.00"),
                ) if cod_item else Decimal("0.00")
            )
            allocation_cod_remitted_total = (
                sum(
                    (row.amount for row in cod_item.allocation.remittances.all()),
                    Decimal("0.00"),
                ) if cod_item else Decimal("0.00")
            )
            results.append({
                "id": earning.pk,
                "earning_reference": f"worker-earning:{earning.pk}",
                "booking_id": earning.booking_id,
                "payment_id": earning.payment_id,
                "payment_reference": (
                    earning.payment.razorpay_payment_id
                    if earning.payment_id and earning.payment.razorpay_payment_id else ""
                ),
                "service_title": (
                    f"Travel pay · {earning.booking.service.title}" if earning.cancelled_assignment_id else
                    f"Additional work · {earning.extra_work.reason}"
                    if earning.extra_work_id
                    else (
                        f"Service recovery · {earning.booking.service.title}"
                        if getattr(earning.booking, "rework_source", None) is not None
                        else earning.booking.service.title
                    )
                ),
                "earning_source": (
                    "arrival_compensation" if earning.cancelled_assignment_id else
                    "airway_funded_recovery"
                    if getattr(earning.booking, "rework_source", None) is not None
                    else "customer_payment"
                ),
                "extra_work_id": earning.extra_work_id,
                "settlement_period_start": (
                    earning.settlement_batch.period_start.isoformat()
                    if earning.settlement_batch_id else None
                ),
                "settlement_period_end": (
                    earning.settlement_batch.period_end.isoformat()
                    if earning.settlement_batch_id else None
                ),
                "settlement_status": (
                    earning.settlement_batch.status
                    if earning.settlement_batch_id else None
                ),
                "withdrawal_request_id": earning.withdrawal_request_id,
                "available_at": earning.available_at.isoformat() if earning.available_at else None,
                "gross_amount": str(earning.gross_amount),
                "commission_rate": str(earning.commission_rate) if earning.commission_rate is not None else None,
                "commission_amount": str(earning.commission_amount) if earning.commission_amount is not None else None,
                "adjustment_amount": str(earning.adjustment_amount),
                "adjustment_note": earning.adjustment_note,
                "amount": str(earning.net_amount) if earning.net_amount is not None else "0.00",
                "cod_original_worker_payout": str(cod_item.worker_payout) if cod_item else None,
                "cod_additional_payout_due": str(cod_item.additional_worker_payout_due) if cod_item else None,
                "cod_remittance_due": (
                    str(max(
                        cod_item.allocation.airway_remittance_due
                        - allocation_cod_offset_total - allocation_cod_remitted_total,
                        Decimal("0.00"),
                    )) if cod_item else None
                ),
                **_earning_parts(earning),
                "hold_reason": earning.hold_reason if earning.status == WorkerEarning.Status.ON_HOLD else "",
                "payout_reference": earning.payout_reference,
                "paid_at": earning.paid_at.isoformat() if earning.paid_at else None,
                "created_at": earning.created_at.isoformat() if earning.created_at else "",
            })

        pending_withdrawal_total = WorkerWithdrawalRequest.objects.filter(
            worker=profile,
            status=WorkerWithdrawalRequest.Status.PENDING,
        ).aggregate(total=Sum("amount"))["total"] or Decimal("0.00")
        latest_withdrawal = WorkerWithdrawalRequest.objects.filter(
            worker=profile
        ).order_by("-requested_at", "-pk").first()
        available = totals["available"] or Decimal("0.00")
        reason = ""
        if _worker_has_open_refund_finance_review(profile.pk):
            reason = "finance_review"
        elif pending_withdrawal_total > 0:
            reason = "requested"
        elif cod_remittance_due_total > 0:
            reason = "cash_due"
        elif profile.withdrawal_locked:
            reason = "locked"
        elif profile.status != WorkerProfile.Status.APPROVED:
            reason = "approval"
        elif not payout_banks.current_bank(profile):
            reason = "bank_required"
        elif available < MINIMUM_WORKER_WITHDRAWAL:
            reason = "minimum"
        latest_data = None
        if latest_withdrawal:
            latest_data = {
                "id": latest_withdrawal.pk,
                "amount": format(latest_withdrawal.amount, ".2f"),
                "status": latest_withdrawal.status,
                "requested_at": latest_withdrawal.requested_at.isoformat(),
                "payout_reference": latest_withdrawal.payout_reference,
                "paid_at": latest_withdrawal.paid_at.isoformat() if latest_withdrawal.paid_at else None,
                "admin_note": latest_withdrawal.admin_note,
            }

        return Response({
            "results": results,
            "next_offset": offset + limit if has_more else None,
            "summary": {
                "earned": format(totals["earned"] or Decimal("0.00"), ".2f"),
                "available": format(available, ".2f"),
                "reserved": format(totals["reserved"] or Decimal("0.00"), ".2f"),
                "pending": format(totals["pending"] or Decimal("0.00"), ".2f"),
                "weekly": format(totals["weekly"] or Decimal("0.00"), ".2f"),
                "on_hold": format(totals["on_hold"] or Decimal("0.00"), ".2f"),
                "unpriced": totals["unpriced"],
                "bank_paid": format(bank_paid, ".2f"),
                "cash_kept": format(cod_retained_total, ".2f"),
                "on_hold_gross": format(totals["on_hold_gross"] or Decimal("0.00"), ".2f"),
                "paid": format(totals["paid"] or Decimal("0.00"), ".2f"),
                "cod_remittance_due": format(cod_remittance_due_total, ".2f"),
                "cod_remittance_adjusted": format(cod_remittance_adjusted_total, ".2f"),
                "cod_cash_remitted": format(cod_cash_remitted_total, ".2f"),
            },
            "withdrawal": {
                "minimum_amount": format(MINIMUM_WORKER_WITHDRAWAL, ".2f"),
                "lock_reason": reason,
                "locked": reason not in ("", "minimum", "bank_required"),
                "can_request": not reason,
                "latest_request": latest_data,
            },
        })

    def post(self, request):
        profile = self._profile(request)
        if profile is None:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        from .earnings import create_worker_withdrawal_request
        if ("amount" in request.data or "expected_balance" in request.data) and request.data.get("amount") is None:
            return Response({"detail": "Enter a withdrawal amount."}, status=status.HTTP_400_BAD_REQUEST)
        try:
            withdrawal = create_worker_withdrawal_request(
                profile.pk, bank_version=request.data.get("bank_version"),
                expected_amount=request.data.get("expected_amount"),
                requested_amount=request.data.get("amount"),
                expected_balance=request.data.get("expected_balance"),
                instant_demo=request.data.get("instant_demo") is True,
                reviewed_after=request.data.get("reviewed_after"),
            )
        except DjangoValidationError as exc:
            detail = exc.messages[0] if getattr(exc, "messages", None) else str(exc)
            return Response({"detail": detail}, status=status.HTTP_409_CONFLICT)

        simulated = withdrawal.status == WorkerWithdrawalRequest.Status.PAID
        return Response({
            "detail": ("Demo transfer complete. No real funds were sent." if simulated else
                       "Withdrawal request submitted. The requested amount has been reserved from your available wallet balance."),
            "withdrawal": {
                "id": withdrawal.pk,
                "amount": format(withdrawal.amount, ".2f"),
                "status": withdrawal.status,
                "requested_at": withdrawal.requested_at.isoformat(),
                "payout_reference": withdrawal.payout_reference,
                "demo": simulated,
            },
            "locked": not simulated,
        }, status=status.HTTP_201_CREATED)


class WorkerStreaksView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        streaks = WorkerJobStreak.objects.filter(worker=profile)
        serializer = WorkerJobStreakSerializer(streaks, many=True)
        return Response(serializer.data)


class WorkerMissionWalletView(APIView):
    """Worker-only withdrawable mission/referral reward wallet."""
    permission_classes = [IsAuthenticated]

    def _profile(self, request):
        try:
            return request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return None

    def get(self, request):
        from .missions import MISSION_REWARDS
        profile = self._profile(request)
        if profile is None:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        wallet, _ = WorkerRewardWallet.objects.get_or_create(worker=profile)
        month_start = timezone.localdate().replace(day=1)
        progress = WorkerMonthlyMissionProgress.objects.filter(worker=profile, month_start=month_start).first()
        monthly_jobs = progress.eligible_jobs_count if progress else 0
        milestones = [{
            "jobs": jobs, "reward": str(reward), "achieved": monthly_jobs >= jobs,
            "reference_key": f"monthly-mission-reward:{profile.pk}:{month_start:%Y-%m}:{jobs}" if monthly_jobs >= jobs else None,
        } for jobs, reward in MISSION_REWARDS.items()]
        next_milestone = next((item for item in milestones if not item["achieved"]), None)
        try:
            transaction_offset = int(request.query_params.get("transaction_offset", "0"))
            withdrawal_offset = int(request.query_params.get("withdrawal_offset", "0"))
            if transaction_offset < 0 or withdrawal_offset < 0:
                raise ValueError
        except (TypeError, ValueError):
            return Response({"detail": "History offsets must be non-negative whole numbers."}, status=status.HTTP_400_BAD_REQUEST)
        transaction_limit, withdrawal_limit = 50, 20
        transactions = wallet.transactions.all()
        if request.query_params.get("money_only") == "1":
            transactions = transactions.exclude(amount=0)
        tx_rows = list(transactions.order_by("-created_at", "-pk")[transaction_offset:transaction_offset + transaction_limit + 1])
        wd_rows = list(wallet.withdrawals.order_by("-created_at", "-pk")[withdrawal_offset:withdrawal_offset + withdrawal_limit + 1])
        referral_settings = WorkerReferralSettings.objects.filter(pk=1).first()
        referral_amount = referral_settings.reward_amount if referral_settings else Decimal("150.00")
        referral_active = referral_settings.is_active if referral_settings else True
        referrals = Referral.objects.filter(
            referrer=request.user,
            referral_type=Referral.ReferralType.WORKER,
        ).select_related("referred").order_by("-created_at")
        referral_progress = []
        for referral in referrals:
            referred_profile = getattr(referral.referred, "worker_profile", None)
            completed_eligible_jobs = 0
            if referred_profile is not None:
                completed_eligible_jobs = WorkerRewardTransaction.objects.filter(
                    worker=referred_profile,
                    type=WorkerRewardTransaction.Type.ELIGIBLE_JOB,
                    reference_key__startswith=f"monthly-eligible-job:{referred_profile.pk}:",
                ).count()
            referral_progress.append({
                "referral_id": referral.pk,
                "worker_name": referral.referred.name or "Invited worker",
                "worker_status": referred_profile.status if referred_profile else "not_applied",
                "eligible_jobs_count": min(completed_eligible_jobs, 5),
                "required_jobs": 5,
                "reward_amount": str(referral_amount),
                "rewarded": referral.worker_rewarded,
                "rewarded_at": referral.worker_rewarded_at.isoformat() if referral.worker_rewarded_at else None,
                "status": "rewarded" if referral.worker_rewarded else (
                    "in_progress" if referred_profile and referred_profile.status == WorkerProfile.Status.APPROVED
                    else "awaiting_approval" if referred_profile and referred_profile.status == WorkerProfile.Status.PENDING
                    else "application_not_submitted" if referred_profile is None
                    else "not_eligible"
                ),
            })
        return Response({
            "referral_code": request.user.referral_code,
            "worker_referral_reward_amount": str(referral_amount),
            "worker_referral_active": referral_active,
            "worker_referrals": referral_progress,
            "eligible_jobs_count": wallet.eligible_jobs_count,
            "monthly_eligible_jobs_count": monthly_jobs,
            "mission_month": month_start.strftime("%Y-%m"),
            "minimum_original_service_charge": "500.00",
            "eligibility_rule": "Original service charge strictly greater than ₹500, before discounts and tax.",
            "balance": str(wallet.balance), "total_earned": str(wallet.total_earned),
            "total_withdrawn": str(wallet.total_withdrawn), "next_milestone": next_milestone,
            "jobs_to_next_milestone": next_milestone["jobs"] - monthly_jobs if next_milestone else 0,
            "milestones": milestones,
            "transactions_next_offset": transaction_offset + transaction_limit if len(tx_rows) > transaction_limit else None,
            "withdrawals_next_offset": withdrawal_offset + withdrawal_limit if len(wd_rows) > withdrawal_limit else None,
            "transactions": [{
                "id": row.pk, "type": row.type, "amount": str(row.amount),
                "milestone_jobs": row.milestone_jobs, "booking_id": row.booking_id,
                "referral_id": row.referral_id, "reference_key": row.reference_key,
                "type_display": row.get_type_display(), "description": row.description,
                "created_at": row.created_at.isoformat(),
            } for row in tx_rows[:transaction_limit]],
            "withdrawals": [{
                "id": row.pk, "request_key": row.request_key, "amount": str(row.amount),
                "status": row.status, "payout_upi_id": row.payout_upi_id,
                "payout_destination": row.payout_destination,
                "payout_reference": row.payout_reference, "admin_note": row.admin_note,
                "created_at": row.created_at.isoformat(),
                "processed_at": row.processed_at.isoformat() if row.processed_at else None,
            } for row in wd_rows[:withdrawal_limit]],
        })

    def post(self, request):
        profile = self._profile(request)
        if profile is None:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Only approved workers can request mission reward withdrawals."}, status=status.HTTP_403_FORBIDDEN)
        try:
            amount = Decimal(str(request.data.get("amount", "")))
            if not amount.is_finite() or amount <= 0 or amount.quantize(Decimal("0.01")) != amount:
                raise ValueError
        except Exception:
            return Response({"amount": ["Enter a valid positive amount with up to two decimal places."]}, status=status.HTTP_400_BAD_REQUEST)
        raw_key = str(request.headers.get("Idempotency-Key") or request.data.get("idempotency_key") or "").strip()
        if not raw_key:
            return Response({"detail": "Idempotency-Key is required for reward withdrawal requests."}, status=status.HTTP_400_BAD_REQUEST)
        if len(raw_key) > 80 or any(character.isspace() for character in raw_key):
            return Response({"detail": "Idempotency-Key must be 1–80 characters without spaces."}, status=status.HTTP_400_BAD_REQUEST)
        request_key = f"{profile.pk}:{raw_key}"
        with transaction.atomic():
            profile = WorkerProfile.objects.select_for_update().get(pk=profile.pk)
            wallet, _ = WorkerRewardWallet.objects.get_or_create(worker=profile)
            wallet = WorkerRewardWallet.objects.select_for_update().get(pk=wallet.pk)
            existing = WorkerRewardWithdrawal.objects.filter(worker=profile, request_key=request_key).first()
            if existing is not None:
                if existing.amount != amount:
                    return Response({"detail": "This idempotency key was already used for a different withdrawal amount."}, status=status.HTTP_409_CONFLICT)
                return Response({"id": existing.pk, "request_key": existing.request_key, "amount": str(existing.amount), "status": existing.status, "message": "This withdrawal request was already received."}, status=status.HTTP_200_OK)
            if "expected_balance" in request.data and request.data["expected_balance"] != format(wallet.balance, ".2f"):
                return Response({"detail": "Reward balance changed. Review your payout again."}, status=409)
            instant_demo = request.data.get("instant_demo") is True
            if instant_demo and not payout_banks.demo_enabled():
                return Response({"detail": "Demo transfers are disabled."}, status=409)
            if amount > wallet.balance:
                return Response({"detail": "Withdrawal amount exceeds your available mission reward balance."}, status=status.HTTP_400_BAD_REQUEST)
            try:
                destination = payout_banks.payout_destination(profile, request.data.get("bank_version"))
            except DjangoValidationError as exc:
                return Response({"detail": exc.messages[0]}, status=status.HTTP_409_CONFLICT)
            withdrawal = WorkerRewardWithdrawal.objects.create(
                wallet=wallet, worker=profile, amount=amount, request_key=request_key, payout_destination=destination,
            )
            wallet.balance -= amount
            if instant_demo:
                withdrawal.status = WorkerRewardWithdrawal.Status.PAID
                withdrawal.processed_at = timezone.now()
                withdrawal.payout_reference = f"DEMO-REWARD-{withdrawal.pk}"
                withdrawal.save(update_fields=["status", "processed_at", "payout_reference", "updated_at"])
                wallet.total_withdrawn += amount
            wallet.save(update_fields=["balance", "total_withdrawn", "updated_at"])
            WorkerRewardTransaction.objects.create(
                wallet=wallet, worker=profile, type=WorkerRewardTransaction.Type.WITHDRAWAL,
                amount=amount, reference_key=f"mission-withdrawal:{withdrawal.pk}",
                description=withdrawal.payout_reference or f"Mission reward withdrawal request #{withdrawal.pk}",
            )
            if instant_demo:
                return Response({"id": withdrawal.pk, "request_key": withdrawal.request_key,
                                 "amount": str(amount), "status": withdrawal.status, "demo": True,
                                 "payout_reference": withdrawal.payout_reference}, status=201)
        return Response({"id": withdrawal.pk, "request_key": withdrawal.request_key, "amount": str(withdrawal.amount), "status": withdrawal.status, "message": "Withdrawal request submitted for AIRway review."}, status=status.HTTP_201_CREATED)


class WorkerDocumentUploadView(APIView):
    """Upload a worker ID document (aadhaar / id / photo / other)."""
    permission_classes = [IsAuthenticated]

    def post(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response(
                {"error": "Worker profile not found."},
                status=status.HTTP_404_NOT_FOUND,
            )

        doc_type = request.data.get("doc_type")
        # Approved workers may submit a replacement profile photo for admin
        # review. Their currently verified photo remains active until approval.
        if profile.status != WorkerProfile.Status.PENDING and not (
            profile.status == WorkerProfile.Status.APPROVED
            and doc_type == WorkerDocument.DocumentType.PHOTO
        ):
            return Response(
                {"error": "Only pending applications may upload identity documents. Approved workers may submit a new profile photo for review."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        if not doc_type:
            return Response(
                {"doc_type": ["This field is required."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        valid_types = {choice for choice, _ in WorkerDocument.DocumentType.choices}
        if doc_type not in valid_types:
            return Response(
                {"doc_type": ["Invalid document type."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        uploaded_file = request.data.get("file")
        if not uploaded_file:
            return Response(
                {"file": ["No file provided."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # Reject files larger than 5MB
        if uploaded_file.size > 5 * 1024 * 1024:
            return Response(
                {"file": ["File size must not exceed 5MB."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        # Validate it is a real image (Pillow will raise for non-images)
        try:
            from PIL import Image as PILImage
            PILImage.open(uploaded_file).verify()
        except Exception:
            return Response(
                {"file": ["Uploaded file is not a valid image."]},
                status=status.HTTP_400_BAD_REQUEST,
            )
        uploaded_file.seek(0)

        existing = WorkerDocument.objects.filter(
            worker=profile, doc_type=doc_type
        ).order_by("-created_at").first()
        if existing and existing.status == WorkerDocument.Status.VERIFIED:
            if profile.status != WorkerProfile.Status.APPROVED or doc_type != WorkerDocument.DocumentType.PHOTO:
                return Response(
                    {"error": "This document has already been verified and cannot be replaced."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            # Preserve the approved image and create a separate review record.
            doc = WorkerDocument.objects.create(
                worker=profile,
                doc_type=doc_type,
                file=uploaded_file,
                status=WorkerDocument.Status.PENDING,
            )
        elif existing:
            existing.file = uploaded_file
            existing.status = WorkerDocument.Status.PENDING
            existing.save()
            doc = existing
        else:
            doc = WorkerDocument.objects.create(
                worker=profile,
                doc_type=doc_type,
                file=uploaded_file,
                status=WorkerDocument.Status.PENDING,
            )

        return Response(
            {
                "id": doc.id,
                "doc_type": doc.doc_type,
                "status": doc.status,
                "message": "Document uploaded successfully.",
            },
            status=status.HTTP_201_CREATED,
        )


class WorkerDocumentListView(APIView):
    """List worker documents (without sensitive file URLs)."""
    permission_classes = [IsAuthenticated]

    def get(self, request):
        profile = WorkerProfile.objects.filter(user=request.user).first()
        if profile is None:
            return Response({"results": []})

        docs = WorkerDocument.objects.filter(worker=profile)
        results = [
            {
                "id": doc.id,
                "doc_type": doc.doc_type,
                "status": doc.status,
                "created_at": doc.created_at.isoformat() if doc.created_at else None,
            }
            for doc in docs
        ]
        return Response({"results": results})


class WorkerStatusUpdateView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        try:
            profile = request.user.worker_profile
        except WorkerProfile.DoesNotExist:
            return Response({"detail": "No worker profile found."}, status=status.HTTP_404_NOT_FOUND)

        if profile.status != WorkerProfile.Status.APPROVED:
            return Response(
                {"detail": "Only approved workers can change availability."},
                status=status.HTTP_403_FORBIDDEN,
            )

        online = request.data.get("is_online")
        if not isinstance(online, bool):
            return Response(
                {"is_online": ["A boolean value is required."]},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if online:
            has_service = profile.worker_services.filter(
                service__is_active=True, service__category__is_active=True
            ).exists()
            has_base = valid_pin(profile.latitude, profile.longitude)
            has_schedule = profile.schedules.filter(is_active=True).exists()
            if not all((has_service, has_base, has_schedule)):
                return Response(
                    {"detail": "Check your registered map pin, approved services and working hours before going online."},
                    status=status.HTTP_409_CONFLICT,
                )

        with transaction.atomic():
            profile.is_online = online
            profile.save(update_fields=["is_online", "updated_at"])
            # Offline workers still receive and keep eligible offers until expiry.
        return Response({"is_online": profile.is_online})


class WorkerOfferViewSet(viewsets.ModelViewSet):
    """
    Worker job offers API.

    Workers can:
    - List their pending job offers
    - Accept an offer (creates BookingAssignment, transitions booking to ASSIGNED,
      and auto-creates an idempotent Razorpay payment order)
    - Decline an offer (marks offer as declined)
    - Withdraw an offer (retracts their own offer)
    """
    permission_classes = [permissions.IsAuthenticated]
    # Offer changes pass through accept, decline or withdraw with current eligibility.
    http_method_names = ["get", "post", "options", "head"]

    def create(self, request, *args, **kwargs):
        return Response({"detail": "Only dispatch can create offers."}, status=405)

    def get_queryset(self):
        from django.db.models import Case, When
        from django.db.models.functions import Coalesce

        return WorkerOffer.objects.filter(
            worker__user=self.request.user,
            worker__status=WorkerProfile.Status.APPROVED,
        ).select_related(
            "booking__service", "booking__variant", "booking__address", "booking__customer", "booking__order_item__order", "worker__user", "order", "appointment_group"
        ).prefetch_related(
            "booking__form_responses__form_field",
            "booking__booking_addons__addon",
            "order__items__booking__service",
            "order__items__booking__variant",
            Prefetch("appointment_group__bookings", to_attr="offer_lines",
                     queryset=Booking.objects.select_related("service", "variant", "order_item")),
        ).order_by(
            Case(When(status=WorkerOffer.Status.PENDING, then=0), default=1),
            Coalesce("last_alert_at", "offered_at").desc(), "-pk",
        )

    def get_serializer_class(self):
        from apps.bookings.serializers import WorkerOfferSerializer
        return WorkerOfferSerializer

    def list(self, request, *args, **kwargs):
        """Override list to return 404 if user has no worker profile."""
        try:
            profile = WorkerProfile.objects.get(user=request.user)
        except WorkerProfile.DoesNotExist:
            return Response(
                {"detail": "No worker profile found."},
                status=status.HTTP_404_NOT_FOUND,
            )
        if profile.status != WorkerProfile.Status.APPROVED:
            return Response(
                {"detail": "Worker profile is not approved."},
                status=status.HTTP_403_FORBIDDEN,
            )
        WorkerOffer.expire_due(worker=profile)
        return super().list(request, *args, **kwargs)

    def retrieve(self, request, *args, **kwargs):
        offer = self.get_object()
        if WorkerOffer.expire_due(pk=offer.pk):
            offer.refresh_from_db()
        return Response(self.get_serializer(offer).data)

    @action(detail=True, methods=["post"], url_path="accept")
    def accept(self, request, pk=None):
        """Atomically accept either a standalone booking or every line in an order."""
        offer = self.get_object()
        payment_order_id = None
        now = timezone.now()
        with transaction.atomic():
            # Lock the parent order before any offer rows. This consistent lock
            # order prevents deadlocks when two workers accept different offers
            # for the same order at nearly the same time.
            order_offer = bool(offer.order_id)
            group_offer = bool(offer.appointment_group_id)
            order = None
            group = None
            if order_offer:
                order = Order.objects.select_for_update().get(pk=offer.order_id)
            elif group_offer:
                group = AppointmentGroup.objects.get(pk=offer.appointment_group_id)
                order = Order.objects.select_for_update().get(pk=group.order_id)
            else:
                parent_order_id = OrderItem.objects.filter(
                    booking_id=offer.booking_id
                ).values_list("order_id", flat=True).first()
                if parent_order_id:
                    order = Order.objects.select_for_update().get(pk=parent_order_id)
                else:
                    # Standalone offers for the same booking must serialize on
                    # the booking row BEFORE locking individual offer rows.
                    # Otherwise competing workers can each hold their offer
                    # while waiting for the booking, deadlocking when the first
                    # winner withdraws every other pending offer.
                    Booking.objects.select_for_update(of=("self",)).get(
                        pk=offer.booking_id
                    )
            offer = WorkerOffer.objects.select_for_update().get(pk=offer.pk)
            worker = WorkerProfile.objects.select_for_update().get(pk=offer.worker_id)
            if worker.user_id != request.user.id:
                return Response({"detail": "This offer does not belong to you."}, status=status.HTTP_404_NOT_FOUND)
            if offer.status != WorkerOffer.Status.PENDING:
                if (
                    offer.status == WorkerOffer.Status.WITHDRAWN
                    and BookingAssignment.objects.filter(booking_id=offer.booking_id).exists()
                ):
                    detail = "This booking has already been assigned to another professional."
                else:
                    detail = f"Offer is already {offer.get_status_display().lower()}."
                return Response({"detail": detail}, status=status.HTTP_400_BAD_REQUEST)
            now = timezone.now()
            if WorkerOffer.expire_due(pk=offer.pk):
                return Response(
                    {"detail": "This request has expired because its scheduled service time has arrived."},
                    status=status.HTTP_409_CONFLICT,
                )
            if worker.status != WorkerProfile.Status.APPROVED or not worker.is_online:
                return Response({"detail": "Only online, approved workers can accept offers."}, status=status.HTTP_409_CONFLICT)
            from apps.bookings.emergency_replacement import excluded_workers
            if worker.pk in excluded_workers([offer.booking]):
                return Response({"detail": "AIRway released you from this appointment."}, status=409)
            if self.get_serializer(offer).data.get("worker_payout") is None:
                return Response(
                    {"detail": "AIRway cannot calculate a fixed payout for this request yet. Please contact Admin."},
                    status=status.HTTP_409_CONFLICT,
                )

            if group_offer:
                group = AppointmentGroup.objects.select_for_update().get(pk=group.pk)
                bookings = list(
                    Booking.objects.select_for_update(of=("self",))
                    .filter(appointment_group=group)
                    .exclude(status=Booking.Status.CANCELLED)
                    .select_related("service__category", "variant", "address__zone__city")
                    .order_by("pk")
                )
                if not bookings:
                    return Response({"detail": "This appointment no longer has active services."}, status=status.HTTP_409_CONFLICT)
                if order.status not in (Order.Status.AWAITING_ASSIGNMENT, Order.Status.PARTIALLY_CANCELLED):
                    return Response({"detail": "This order is no longer awaiting assignment."}, status=status.HTTP_409_CONFLICT)
                from apps.bookings.dispatcher import DispatcherService
                if not DispatcherService.has_verified_worker_payment(order=order):
                    return Response(
                        {"detail": "The customer's payment must be verified before accepting this appointment."},
                        status=status.HTTP_409_CONFLICT,
                    )
            elif order_offer:
                if offer.status != WorkerOffer.Status.PENDING:
                    return Response({"detail": "This order has already been accepted by another worker."}, status=status.HTTP_409_CONFLICT)
                bookings = list(
                    Booking.objects.select_for_update(of=("self",)).filter(order_item__order=order)
                    .exclude(status=Booking.Status.CANCELLED)
                    .select_related("service__category", "variant", "address__zone__city")
                    .order_by("pk")
                )
                if not bookings:
                    return Response({"detail": "This order no longer has service bookings."}, status=status.HTTP_409_CONFLICT)
                if order.status not in (Order.Status.AWAITING_ASSIGNMENT, Order.Status.PARTIALLY_CANCELLED):
                    return Response({"detail": "This order is no longer awaiting assignment."}, status=status.HTTP_409_CONFLICT)
                from apps.bookings.dispatcher import DispatcherService
                if not DispatcherService.has_verified_worker_payment(order=order):
                    return Response(
                        {"detail": "The customer's payment must be verified before accepting this order."},
                        status=status.HTTP_409_CONFLICT,
                    )
            else:
                standalone_booking = Booking.objects.select_for_update(of=("self",)).select_related(
                    "service__category", "variant", "address__zone__city"
                ).get(pk=offer.booking_id)
                from apps.bookings.dispatcher import DispatcherService
                if order:
                    payment_verified = DispatcherService.has_verified_worker_payment(order=order)
                else:
                    recurring_visit = getattr(standalone_booking, "recurring_wash_visit", None)
                    prepaid_recurring = bool(
                        recurring_visit
                        and recurring_visit.status == recurring_visit.Status.BOOKED
                        and recurring_visit.plan.status in (
                            recurring_visit.plan.Status.PAID_PENDING_SETUP,
                            recurring_visit.plan.Status.ACTIVE,
                        )
                    )
                    payment_verified = prepaid_recurring or DispatcherService.has_verified_worker_payment(
                        booking=standalone_booking
                    )
                if not payment_verified:
                    return Response(
                        {"detail": "The customer's verified payment is required before accepting this service."},
                        status=status.HTTP_409_CONFLICT,
                    )
                bookings = [standalone_booking]

            if order_offer:
                from apps.bookings.dispatcher import DispatcherService
                if not DispatcherService.order_schedule_is_compatible(bookings):
                    return Response({"detail": "The service times in this order overlap. Please reschedule the order before worker assignment."}, status=status.HTTP_409_CONFLICT)

            if any(
                booking.status not in (Booking.Status.PENDING, Booking.Status.CONFIRMED)
                or BookingAssignment.objects.filter(booking=booking).exists()
                for booking in bookings
            ):
                return Response({"detail": "This booking or order has already been assigned."}, status=status.HTTP_400_BAD_REQUEST)

            from apps.bookings.dispatcher import DispatcherService
            from apps.workers.eligibility import required_worker_gender_for_booking
            for booking in bookings:
                if not booking.address_id:
                    return Response({"detail": "The service address is unavailable."}, status=409)
                duration = (
                    booking.variant.duration_minutes
                    if booking.variant_id and booking.variant.duration_minutes
                    else booking.service.duration_minutes
                ) or 60
                quantity = max(int((booking.pricing_snapshot or {}).get("quantity", 1) or 1), 1)
                try:
                    required_gender = required_worker_gender_for_booking(
                        booking.service, booking.customer_answers
                    )
                except ValueError:
                    return Response({"detail": "A service has an invalid professional preference."}, status=status.HTTP_409_CONFLICT)
                eligible = DispatcherService._get_eligible_workers(
                    service=booking.service,
                    address=booking.address,
                    online_only=True,
                    required_tasks=booking.variant.included_tasks if booking.variant_id else [],
                    scheduled_at=booking.scheduled_at,
                    duration_minutes=duration * (
                        1 if booking.service.pricing_type == "per_unit" else quantity
                    ),
                    drop_scheduled_at=(
                        booking.drop_scheduled_at
                        if booking.booking_mode == Booking.BookingMode.PICKUP_DROP else None
                    ),
                    exclude_booking_id=booking.pk,
                    exclude_customer_id=booking.customer_id,
                    required_gender=required_gender,
                ).filter(pk=worker.pk).exists()
                if not eligible:
                    return Response(
                        {"detail": "You are no longer eligible or available for every service in this order." if order_offer else "You are no longer eligible or available for this booking time."},
                        status=status.HTTP_409_CONFLICT,
                    )

            if group_offer:
                from apps.availability.models import WorkerBlockedSlot
                from apps.bookings.services import _booking_intervals, _intervals_overlap

                group_duration = 0
                for booking in bookings:
                    duration = (
                        booking.variant.duration_minutes
                        if booking.variant_id and booking.variant.duration_minutes
                        else booking.service.duration_minutes
                    ) or 60
                    quantity = max(int((booking.pricing_snapshot or {}).get("quantity", 1) or 1), 1)
                    duration *= 1 if booking.service.pricing_type == "per_unit" else quantity
                    group_duration += duration + max(int(booking.service.buffer_minutes or 0), 0)

                group_start = group.scheduled_at
                group_end = group_start + timedelta(minutes=max(group_duration, 1))
                local_start = timezone.localtime(group_start)
                local_end = timezone.localtime(group_end)
                if local_start.date() != local_end.date() or not worker.schedules.filter(
                    weekday=local_start.weekday(),
                    is_active=True,
                    start_time__lte=local_start.time(),
                    end_time__gte=local_end.time(),
                ).exists():
                    return Response(
                        {"detail": "Your working schedule no longer covers the full appointment duration."},
                        status=status.HTTP_409_CONFLICT,
                    )
                if WorkerBlockedSlot.objects.filter(
                    worker=worker.user, start_at__lt=group_end, end_at__gt=group_start
                ).exists() or worker.leaves.filter(
                    status="approved", start_at__lt=group_end, end_at__gt=group_start
                ).exists():
                    return Response(
                        {"detail": "You have a blocked time or leave during this appointment."},
                        status=status.HTTP_409_CONFLICT,
                    )
                existing_assignments = BookingAssignment.objects.filter(
                    worker=worker,
                    booking__status__in=(
                        Booking.Status.ASSIGNED, Booking.Status.CONFIRMED,
                        Booking.Status.IN_PROGRESS,
                    ),
                ).exclude(booking__appointment_group=group).select_related(
                    "booking__service", "booking__variant"
                )
                for existing_assignment in existing_assignments:
                    existing = existing_assignment.booking
                    occupied = DispatcherService._assigned_booking_intervals(existing)
                    if any(
                        _intervals_overlap((group_start, group_end), interval)
                        for interval in occupied
                    ):
                        return Response(
                            {"detail": "You are no longer available for the full appointment duration."},
                            status=status.HTTP_409_CONFLICT,
                        )

            from apps.workers.earnings import snapshot_worker_earning_for_assignment
            assignments = []
            for booking in bookings:
                assignment = BookingAssignment.objects.create(
                    booking=booking, worker=worker, accepted_at=now,
                )
                snapshot_worker_earning_for_assignment(booking, worker)
                assignments.append(assignment)
                old_status = booking.status
                booking.status = Booking.Status.ASSIGNED
                booking.save(update_fields=["status", "updated_at"])
                BookingStatusHistory.objects.create(
                    booking=booking, from_status=old_status,
                    to_status=Booking.Status.ASSIGNED, changed_by=worker.user,
                    note=(
                        f"Worker accepted appointment group #{group.group_number}"
                        if group_offer else
                        "Worker accepted complete order offer" if order_offer else
                        "Worker accepted service line from parent order" if order else
                        "Worker accepted job offer"
                    ),
                )
                assignment_payload = {
                    "booking_id": booking.pk,
                    "order_id": order.pk if order else None,
                    "appointment_group_id": group.pk if group_offer else None,
                    "worker_id": worker.pk,
                }
                Notification.objects.create(
                    user=booking.customer,
                    type=Notification.Type.BOOKING_ASSIGNED,
                    title="Worker Assigned",
                    body=f"Your service is now assigned to {worker.user.name or 'an AIRway professional'}.",
                    channel=Notification.Channel.IN_APP,
                    data=assignment_payload,
                )
                from apps.notifications.service import send_push_notification
                transaction.on_commit(
                    lambda customer=booking.customer, payload=assignment_payload:
                        send_push_notification(
                            customer,
                            "Worker Assigned",
                            "Your AIRway professional has accepted the service.",
                            data=payload,
                            channel_id="airway_booking_updates",
                        ), robust=True,
                )

            from apps.bookings.follow_up import close_dispatch
            close_dispatch([item.pk for item in bookings])
            offer.status = WorkerOffer.Status.ACCEPTED
            offer.accepted_at = now
            offer.responded_at = now
            offer.save(update_fields=["status", "accepted_at", "responded_at", "updated_at"])
            if group_offer:
                WorkerOffer.objects.filter(
                    appointment_group=group, status=WorkerOffer.Status.PENDING
                ).exclude(pk=offer.pk).update(
                    status=WorkerOffer.Status.WITHDRAWN, responded_at=now
                )
                WorkerOffer.objects.filter(
                    booking__in=bookings, appointment_group__isnull=True,
                    order__isnull=True, status=WorkerOffer.Status.PENDING,
                ).update(status=WorkerOffer.Status.WITHDRAWN, responded_at=now)
                active_ids = list(
                    order.items.exclude(booking__status=Booking.Status.CANCELLED)
                    .values_list("booking_id", flat=True)
                )
                if active_ids and all(
                    BookingAssignment.objects.filter(booking_id=booking_id).exists()
                    for booking_id in active_ids
                ):
                    order.status = (
                        Order.Status.PARTIALLY_CANCELLED
                        if order.items.filter(booking__status=Booking.Status.CANCELLED).exists()
                        else Order.Status.AWAITING_PAYMENT
                    )
                    order.save(update_fields=["status", "updated_at"])
            elif order_offer:
                WorkerOffer.objects.filter(
                    order=order, status=WorkerOffer.Status.PENDING
                ).exclude(pk=offer.pk).update(
                    status=WorkerOffer.Status.WITHDRAWN, responded_at=now
                )
                order.status = (
                    Order.Status.PARTIALLY_CANCELLED
                    if order.items.filter(booking__status=Booking.Status.CANCELLED).exists()
                    else Order.Status.AWAITING_PAYMENT
                )
                order.save(update_fields=["status", "updated_at"])
            else:
                # Each service line has its own offer and worker assignment.
                WorkerOffer.objects.filter(
                    booking=bookings[0], order__isnull=True,
                    status=WorkerOffer.Status.PENDING,
                ).exclude(pk=offer.pk).update(
                    status=WorkerOffer.Status.WITHDRAWN, responded_at=now
                )
                if order:
                    active_ids = list(
                        order.items.exclude(booking__status=Booking.Status.CANCELLED)
                        .values_list("booking_id", flat=True)
                    )
                    if active_ids and all(
                        BookingAssignment.objects.filter(booking_id=booking_id).exists()
                        for booking_id in active_ids
                    ):
                        order.status = (
                            Order.Status.PARTIALLY_CANCELLED
                            if order.items.filter(booking__status=Booking.Status.CANCELLED).exists()
                            else Order.Status.AWAITING_PAYMENT
                        )
                        order.save(update_fields=["status", "updated_at"])

        response_data = {
            "status": "accepted",
            "detail": (f"Appointment group #{group.group_number} accepted successfully." if group_offer else "Complete order accepted successfully." if order_offer else "Offer accepted successfully."),
            "booking_status": bookings[0].status,
            "assignment_id": assignments[0].pk,
            "assigned_booking_ids": [booking.pk for booking in bookings],
            "order_id": order.pk if order else None,
        }
        if payment_order_id:
            response_data["payment_order_id"] = payment_order_id
        return Response(response_data)

    @action(detail=True, methods=["post"], url_path="decline")
    def decline(self, request, pk=None):
        """Decline an offer and advance dispatch when the current batch is exhausted."""
        offer = self.get_object()
        with transaction.atomic():
            offer = WorkerOffer.objects.select_for_update().get(pk=offer.pk)
            if offer.worker.user_id != request.user.id:
                return Response({"detail": "This offer does not belong to you."}, status=status.HTTP_404_NOT_FOUND)
            if offer.status != WorkerOffer.Status.PENDING:
                return Response({"detail": f"Offer is already {offer.get_status_display().lower()}."}, status=status.HTTP_400_BAD_REQUEST)
            if WorkerOffer.expire_due(pk=offer.pk):
                return Response({"detail": "This request has expired."}, status=status.HTTP_409_CONFLICT)
            offer.status = WorkerOffer.Status.DECLINED
            offer.responded_at = timezone.now()
            offer.save(update_fields=["status", "responded_at", "updated_at"])
            order_id = offer.order_id
            booking_id = offer.booking_id
        if order_id and not WorkerOffer.objects.filter(order_id=order_id, status=WorkerOffer.Status.PENDING).exists():
            from apps.bookings.models import Order
            from apps.bookings.dispatcher import DispatcherService
            DispatcherService.dispatch_order(Order.objects.get(pk=order_id))
        elif not order_id and not WorkerOffer.objects.filter(booking_id=booking_id, order__isnull=True, status=WorkerOffer.Status.PENDING).exists():
            from apps.bookings.dispatcher import DispatcherService
            DispatcherService.dispatch_offers(Booking.objects.get(pk=booking_id))
        return Response({"detail": "Offer declined."})

    @action(detail=True, methods=["post"], url_path="withdraw")
    def withdraw(self, request, pk=None):
        """Withdraw a pending offer and advance dispatch when its batch is exhausted."""
        offer = self.get_object()
        with transaction.atomic():
            offer = WorkerOffer.objects.select_for_update().get(pk=offer.pk)
            if offer.worker.user_id != request.user.id:
                return Response({"detail": "Cannot withdraw offer from another user."}, status=status.HTTP_403_FORBIDDEN)
            if offer.status != WorkerOffer.Status.PENDING:
                return Response(
                    {"detail": f"Cannot withdraw offer in {offer.get_status_display().lower()} state."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            # A worker decline ends this round. Only the scheduled reminder
            # may invite them again. WITHDRAWN is for system changes.
            if WorkerOffer.expire_due(pk=offer.pk):
                return Response({"detail": "This request has expired."}, status=status.HTTP_409_CONFLICT)
            offer.status = WorkerOffer.Status.DECLINED
            offer.responded_at = timezone.now()
            offer.save(update_fields=["status", "responded_at", "updated_at"])
            order_id, booking_id = offer.order_id, offer.booking_id
        if order_id and not WorkerOffer.objects.filter(order_id=order_id, status=WorkerOffer.Status.PENDING).exists():
            from apps.bookings.models import Order
            from apps.bookings.dispatcher import DispatcherService
            DispatcherService.dispatch_order(Order.objects.get(pk=order_id))
        elif not order_id and not WorkerOffer.objects.filter(
            booking_id=booking_id, order__isnull=True, status=WorkerOffer.Status.PENDING
        ).exists():
            from apps.bookings.dispatcher import DispatcherService
            DispatcherService.dispatch_offers(Booking.objects.get(pk=booking_id))
        return Response({"detail": "Offer withdrawn."})


class CustomerVerifiedWorkerProfileView(APIView):
    """Expose only admin-approved professional information to the assigned customer."""
    permission_classes = [IsAuthenticated]

    def get(self, request, booking_id):
        booking = Booking.objects.select_related(
            "customer", "assignment__worker__user"
        ).filter(pk=booking_id, customer=request.user).first()
        if booking is None:
            return Response({"detail": "Booking not found."}, status=status.HTTP_404_NOT_FOUND)
        assignment = getattr(booking, "assignment", None)
        if assignment is None or assignment.accepted_at is None:
            return Response({"detail": "A worker has not accepted this booking yet."}, status=status.HTTP_409_CONFLICT)
        worker = assignment.worker
        if worker.status != WorkerProfile.Status.APPROVED:
            return Response({"detail": "Worker profile is not currently available."}, status=status.HTTP_404_NOT_FOUND)
        photo = worker.documents.filter(
            doc_type=WorkerDocument.DocumentType.PHOTO,
            status=WorkerDocument.Status.VERIFIED,
        ).order_by("-created_at", "-id").first()
        try:
            photo_url = request.build_absolute_uri(photo.file.url) if photo else None
        except Exception:
            photo_url = None
        verified_services = worker.worker_services.filter(
            capabilities_verified=True,
            service__is_active=True,
            service__category__is_active=True,
        ).select_related("service", "service__category").order_by("service__title")
        services = [{
            "service": row.service.title,
            "category": row.service.category.title,
            "experience_years": row.experience_years,
            "verified_skills": row.capabilities or [],
        } for row in verified_services]
        completed_jobs = BookingAssignment.objects.filter(
            worker=worker, booking__status=Booking.Status.COMPLETED
        ).count()
        return Response({
            "worker_id": worker.pk,
            "name": worker.user.name or "AIRway Professional",
            "photo_url": photo_url,
            "bio": worker.bio,
            "experience_years": worker.experience_years,
            "qualification": worker.qualification,
            "rating": str(worker.rating_avg),
            "rating_count": worker.rating_count,
            "completed_jobs": completed_jobs,
            "services": services,
            "verified": True,
        })
