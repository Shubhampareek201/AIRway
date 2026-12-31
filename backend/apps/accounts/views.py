
from decimal import Decimal

import logging
import json
import os
import re
from urllib.parse import urlencode
from urllib.request import Request, urlopen
from urllib.error import HTTPError, URLError
from difflib import SequenceMatcher

from django.core.cache import cache
from django.contrib.auth import get_user_model
from django.contrib.auth.hashers import make_password
from django.db import transaction
from django.utils import timezone
from apps.workers.models import WorkerProfile

from firebase_admin import auth
from rest_framework.throttling import AnonRateThrottle
from rest_framework.exceptions import AuthenticationFailed, APIException
from rest_framework import status
from rest_framework.parsers import FormParser, JSONParser, MultiPartParser
from rest_framework.permissions import AllowAny, IsAuthenticated
from rest_framework.response import Response
from rest_framework.views import APIView

from rest_framework_simplejwt.tokens import RefreshToken

from apps.core.models import City, Zone
from apps.catalog.models import Service
from apps.workers.models import WorkerDocument

from .firebase_service import verify_firebase_token
from .public import policy_details
from .models import Address, DeviceToken, CustomerVehicle, FavoriteService, Referral, AccountDeletionRequest, ConsentLog
from .serializers import (
    AddressCreateSerializer,
    AddressSerializer,
    RegisterSerializer,
    LoginSerializer,
    ChangePasswordSerializer,
    ResetPasswordSerializer,
    ProfileCompletionSerializer,
    AccountProfileUpdateSerializer,
    CustomerVehicleSerializer,
    FavoriteServiceSerializer,
)

User = get_user_model()
logger = logging.getLogger(__name__)
LEGAL_DOCUMENT_VERSION = "launch-1" if policy_details()["approved"] else "draft-1"


def _record_legal_consent(user, request):
    ip_address = request.META.get("REMOTE_ADDR")
    for document in (ConsentLog.Document.TERMS, ConsentLog.Document.PRIVACY):
        ConsentLog.objects.get_or_create(
            user=user,
            document=document,
            version=LEGAL_DOCUMENT_VERSION,
            defaults={"ip_address": ip_address},
        )




class SignInThrottle(AnonRateThrottle):
    scope = "airway_auth"
    rate = "30/min"


class PhoneProofThrottle(AnonRateThrottle):
    scope = "airway_phone_proof"
    rate = "10/min"


def _verified_phone(request):
    """Bind password operations to a recent, revoked-token-checked Firebase SMS sign-in."""
    token = request.data.get("id_token")
    phone = request.data.get("phone")
    if not isinstance(token, str) or not token or len(token) > 8192 or not isinstance(phone, str) or not re.fullmatch(r"\+91[6-9][0-9]{9}", phone):
        raise AuthenticationFailed("Verify your mobile number again.")
    try:
        claims = verify_firebase_token(token)
    except (ValueError, auth.InvalidIdTokenError, auth.RevokedIdTokenError, auth.UserDisabledError):
        raise AuthenticationFailed("Verify your mobile number again.") from None
    except Exception:
        raise APIException("Phone verification unavailable. Try again later.") from None
    auth_time = claims.get("auth_time")
    if (claims.get("phone_number") != phone
            or (claims.get("firebase") or {}).get("sign_in_provider") != "phone"
            or type(auth_time) is not int
            or not -30 <= timezone.now().timestamp() - auth_time <= 300):
        raise AuthenticationFailed("A fresh SMS verification is required.")
    return phone, auth_time


class FirebaseLoginView(APIView):
    throttle_classes = [SignInThrottle]
    permission_classes = [AllowAny]
    authentication_classes = []

    def post(self, request):
        id_token = request.data.get("id_token")

        if not isinstance(id_token, str) or not id_token or len(id_token) > 8192:
            return Response(
                {"error": "Firebase ID token is required."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            decoded = verify_firebase_token(id_token)

        except (
            ValueError,
            auth.InvalidIdTokenError,
            auth.ExpiredIdTokenError,
            auth.RevokedIdTokenError,
            auth.UserDisabledError,
        ):
            return Response(
                {"error": "Invalid or expired authentication token."},
                status=status.HTTP_401_UNAUTHORIZED,
            )

        except Exception:
            logger.exception(
                "AIRway Firebase authentication failed"
            )
            return Response(
                {"error": "Authentication service unavailable."},
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )

        firebase_data = decoded.get("firebase", {})
        provider = firebase_data.get("sign_in_provider") if isinstance(firebase_data, dict) else None
        phone = decoded.get("phone_number")
        firebase_uid = decoded.get("uid") or decoded.get("sub")

        if provider == "phone":
            if not isinstance(phone, str) or not re.fullmatch(r"\+91[6-9][0-9]{9}", phone):
                return Response(
                    {"error": "Verified Indian phone login required."},
                    status=status.HTTP_403_FORBIDDEN,
                )
            lookup = {"phone": phone}
            defaults = {"password": make_password(None)}
            existing_account = User.objects.filter(phone=phone).exists()
        elif provider == "google.com":
            if not isinstance(firebase_uid, str) or not firebase_uid:
                return Response(
                    {"error": "Verified Google identity is required."},
                    status=status.HTTP_403_FORBIDDEN,
                )
            if decoded.get("email_verified") is not True:
                return Response(
                    {"error": "A verified Google email is required."},
                    status=status.HTTP_403_FORBIDDEN,
                )
            lookup = {"firebase_uid": firebase_uid}
            defaults = {
                "phone": None,
                "password": make_password(None),
                "name": str(decoded.get("name") or "").strip()[:150],
                "email": str(decoded.get("email") or "").strip().lower(),
            }
            existing_account = User.objects.filter(firebase_uid=firebase_uid).exists()
        else:
            return Response(
                {"error": "Use verified Google or Indian phone sign-in."},
                status=status.HTTP_403_FORBIDDEN,
            )

        if not existing_account and (
            request.data.get("terms_accepted") is not True
            or request.data.get("privacy_accepted") is not True
        ):
            return Response(
                {"error": "Accept the Terms & Conditions and Privacy Policy before creating your account."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        try:
            with transaction.atomic():
                user, created = User.objects.get_or_create(
                    **lookup,
                    defaults=defaults,
                )
                if not created and user.last_password_change:
                    signed_in_at = decoded.get("auth_time")
                    if type(signed_in_at) is not int or signed_in_at <= user.last_password_change.timestamp():
                        return Response({"error": "Sign in again to continue."}, status=401)
                if created or (
                    request.data.get("terms_accepted") is True
                    and request.data.get("privacy_accepted") is True
                ):
                    _record_legal_consent(user, request)
                referral_code = request.data.get("referral_code")
                if referral_code and not created:
                    raise ValueError("Referral codes can only be applied when creating a new AIRway account.")
                if created and referral_code:
                    from .referrals import apply_referral_code
                    apply_referral_code(user, referral_code, request=request)
        except ValueError as exc:
            return Response({"error": str(exc)}, status=status.HTTP_400_BAD_REQUEST)

        if not user.is_active:
            return Response(
                {"error": "Account disabled."},
                status=status.HTTP_403_FORBIDDEN,
            )

        refresh = RefreshToken.for_user(user)

        return Response({
            "access": str(refresh.access_token),
            "refresh": str(refresh),
            "user": {
                "id": user.id,
                "phone": user.phone,
                "name": user.name,
                "email": user.email,
                "active_mode": user.active_mode,
            },
            "is_new_user": created,
            "profile_complete": bool(user.name and user.name.strip()),
        })


class RegisterView(APIView):
    throttle_classes = [PhoneProofThrottle]
    permission_classes = [AllowAny]
    authentication_classes = []

    def post(self, request):
        if (
            request.data.get("terms_accepted") is not True
            or request.data.get("privacy_accepted") is not True
        ):
            return Response(
                {"error": "Accept the Terms & Conditions and Privacy Policy before creating your account."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        _verified_phone(request)
        serializer = RegisterSerializer(data=request.data, context={"request": request})
        if not serializer.is_valid():
            errors = serializer.errors
            error_msg = next(iter(errors.values()))[0] if errors else "Invalid data."
            if isinstance(error_msg, list):
                error_msg = error_msg[0]
            return Response({"error": error_msg}, status=status.HTTP_400_BAD_REQUEST)
        try:
            with transaction.atomic():
                # RegisterSerializer.create applies a supplied referral code
                # inside its own atomic block. Do not apply it a second time here.
                user = serializer.save()
                _record_legal_consent(user, request)
        except ValueError as exc:
            return Response({"error": str(exc)}, status=status.HTTP_400_BAD_REQUEST)

        refresh = RefreshToken.for_user(user)
        return Response({
            "access": str(refresh.access_token),
            "refresh": str(refresh),
            "user": {
                "id": user.id,
                "phone": user.phone,
                "name": user.name,
                "active_mode": user.active_mode,
            },
            "message": "Account created successfully."
        }, status=status.HTTP_201_CREATED)


class LoginView(APIView):
    throttle_classes = [SignInThrottle]
    permission_classes = [AllowAny]
    authentication_classes = []

    def post(self, request):
        serializer = LoginSerializer(data=request.data)
        if not serializer.is_valid():
            errors = serializer.errors
            error_msg = next(iter(errors.values()))[0] if errors else "Invalid credentials."
            if isinstance(error_msg, list):
                error_msg = error_msg[0]
            return Response({"error": error_msg}, status=status.HTTP_400_BAD_REQUEST)
        user = serializer.validated_data['user']
        refresh = RefreshToken.for_user(user)
        return Response({
            "access": str(refresh.access_token),
            "refresh": str(refresh),
            "user": {
                "id": user.id,
                "phone": user.phone,
                "name": user.name,
                "email": user.email,
                "active_mode": user.active_mode,
            },
            "profile_complete": bool(user.name and user.name.strip()),
        })


class DeviceTokenView(APIView):
    """Register or remove the authenticated user's Firebase device token."""
    permission_classes = [IsAuthenticated]

    def post(self, request):
        token = request.data.get("token")
        platform = request.data.get("platform", "android")
        if not isinstance(token, str) or not token.strip() or len(token) > 512:
            return Response({"token": ["A valid device token is required."]}, status=status.HTTP_400_BAD_REQUEST)
        if platform not in ("android", "ios", "web"):
            return Response({"platform": ["Choose android, ios or web."]}, status=status.HTTP_400_BAD_REQUEST)
        DeviceToken.objects.update_or_create(
            token=token.strip(),
            defaults={
                "user": request.user, "platform": platform,
                "native_job_alerts": platform == "android" and request.data.get("native_job_alerts") is True,
            },
        )
        return Response({"registered": True}, status=status.HTTP_200_OK)

    def delete(self, request):
        token = request.data.get("token")
        if not isinstance(token, str) or not token.strip():
            return Response({"token": ["A valid device token is required."]}, status=status.HTTP_400_BAD_REQUEST)
        DeviceToken.objects.filter(user=request.user, token=token.strip()).delete()
        return Response({"unregistered": True}, status=status.HTTP_200_OK)


class CurrentUserView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        user = request.user

        data = {
            "id": user.id,
            "phone": user.phone,
            "name": user.name,
            "email": user.email,
            "gender": user.gender,
            "language": user.language,
            "referral_code": user.referral_code,
            "photo_url": request.build_absolute_uri(user.photo.url) if user.photo else None,
            "has_usable_password": user.has_usable_password(),
            "active_mode": user.active_mode,
            "profile_complete": bool(user.name and user.name.strip()),
            "can_switch_to_worker": user.active_mode == User.Mode.WORKER,
            "worker_application_status": self._get_worker_application_status(user),
        }

        # Add worker profile if exists
        try:
            profile = user.worker_profile
            area = profile.registered_area
            data["worker_profile"] = {
                "id": profile.id,
                "latitude": profile.latitude,
                "longitude": profile.longitude,
                "status": profile.status,
                "gender": profile.gender,
                "is_online": profile.is_online,
                "rating_avg": float(profile.rating_avg) if profile.rating_avg else None,
                "experience_years": profile.experience_years,
                "qualification": profile.qualification,
                "equipment_details": profile.equipment_details,
                "residential_address": profile.residential_address,
                "landmark": profile.landmark,
                "bio": profile.bio,
                "rejection_reason": profile.rejection_reason,
                "photo_url": self._get_worker_photo_url(profile, request),
                "has_photo": profile.documents.filter(
                    doc_type=WorkerDocument.DocumentType.PHOTO
                ).exists(),
                "id_type": self._get_worker_id_type(profile),
                "service_ids": list(profile.worker_services.values_list("service_id", flat=True)),
                "zone_ids": [area.pk] if area else [],
                "schedule": {
                    str(slot.weekday): {
                        "start": slot.start_time.strftime("%H:%M"),
                        "end": slot.end_time.strftime("%H:%M"),
                    }
                    for slot in profile.schedules.filter(is_active=True)
                },
            }
        except WorkerProfile.DoesNotExist:
            pass

        # Add customer profile if exists (placeholder for future implementation)
        # customer_profile relationship not yet defined in User model
        if hasattr(user, 'customer_profile'):
            data["customer_profile"] = {}

        return Response(data)

    def _get_worker_application_status(self, user):
        """Return worker application status for customers who applied."""
        try:
            profile = user.worker_profile
            return {
                "has_application": True,
                "status": profile.status,
                "rejection_reason": profile.rejection_reason,
            }
        except WorkerProfile.DoesNotExist:
            return {
                "has_application": False,
                "status": None,
                "rejection_reason": None,
            }

    def _get_worker_id_type(self, profile):
        document = profile.documents.filter(
            doc_type__in=[
                WorkerDocument.DocumentType.AADHAAR,
                WorkerDocument.DocumentType.ID,
            ]
        ).order_by("-created_at").first()
        return document.doc_type if document else None

    def _get_worker_photo_url(self, profile, request):
        """Return the photo URL from WorkerDocument if available."""
        try:
            photo_doc = profile.documents.filter(
                doc_type=WorkerDocument.DocumentType.PHOTO,
                status=WorkerDocument.Status.VERIFIED
            ).first()
            if photo_doc and photo_doc.file:
                return request.build_absolute_uri(photo_doc.file.url)
        except Exception:
            pass
        return None



class AccountLanguageView(APIView):
    permission_classes = [IsAuthenticated]

    def patch(self, request):
        language = str(request.data.get("language", "")).strip().lower()
        if language not in (User.Language.HINDI, User.Language.ENGLISH):
            return Response(
                {"language": "Choose either 'hi' or 'en'."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        request.user.language = language
        request.user.save(update_fields=["language", "updated_at"])
        return Response({"language": request.user.language})


class LegalConsentView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        accepted = set(
            ConsentLog.objects.filter(
                user=request.user,
                version=LEGAL_DOCUMENT_VERSION,
                document__in=(ConsentLog.Document.TERMS, ConsentLog.Document.PRIVACY),
            ).values_list("document", flat=True)
        )
        return Response({
            "version": LEGAL_DOCUMENT_VERSION,
            "is_draft": LEGAL_DOCUMENT_VERSION.startswith("draft-"),
            "terms_accepted": ConsentLog.Document.TERMS in accepted,
            "privacy_accepted": ConsentLog.Document.PRIVACY in accepted,
            "consent_complete": (
                ConsentLog.Document.TERMS in accepted
                and ConsentLog.Document.PRIVACY in accepted
            ),
        })

    def post(self, request):
        if (
            request.data.get("terms_accepted") is not True
            or request.data.get("privacy_accepted") is not True
        ):
            return Response(
                {"detail": "Both Terms & Conditions and Privacy Policy must be accepted."},
                status=status.HTTP_400_BAD_REQUEST,
            )
        _record_legal_consent(request.user, request)
        return self.get(request)


class CustomerReferralView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        referrals = Referral.objects.filter(
            referrer=request.user
        ).select_related("referred").order_by("-created_at")
        applied = Referral.objects.filter(
            referred=request.user
        ).select_related("referrer").first()
        from .referrals import MINIMUM_ORIGINAL_SERVICE_CHARGE
        completed_count = referrals.filter(rewarded=True).count()
        return Response({
            "referral_code": request.user.referral_code,
            "applied_referral": ({
                "code": applied.referrer.referral_code,
                "rewarded": applied.rewarded,
                "reward_status": applied.reward_status,
                "reward_booking_id": applied.reward_booking_id,
                "original_service_charge": (
                    str(applied.reward_original_service_charge)
                    if applied.reward_original_service_charge is not None else None
                ),
                "rewarded_at": applied.rewarded_at.isoformat() if applied.rewarded_at else None,
            } if applied else None),
            "new_customer_credit": "100.00",
            "referrer_reward": "200.00",
            "minimum_original_service_charge": str(MINIMUM_ORIGINAL_SERVICE_CHARGE),
            "reward_condition": (
                "Both promotional credits are issued after the referred customer's first "
                "completed booking with an original pre-tax, pre-discount service charge "
                "strictly greater than ₹500. Cancelled or refunded bookings do not qualify."
            ),
            "total_referrals": referrals.count(),
            "completed_referrals": completed_count,
            "total_referrer_credits": str(Decimal("200.00") * completed_count),
            "referrals": [{
                "name": row.referred.name or "AIRway customer",
                "status": row.reward_status,
                "rewarded": row.rewarded,
                "reward_booking_id": row.reward_booking_id,
                "original_service_charge": (
                    str(row.reward_original_service_charge)
                    if row.reward_original_service_charge is not None else None
                ),
                "created_at": row.created_at.isoformat(),
                "rewarded_at": row.rewarded_at.isoformat() if row.rewarded_at else None,
            } for row in referrals[:50]],
        })

    def post(self, request):
        from .referrals import apply_referral_code
        try:
            referral = apply_referral_code(
                request.user, request.data.get("referral_code"), request=request
            )
        except ValueError as exc:
            return Response({"detail": str(exc)}, status=status.HTTP_400_BAD_REQUEST)
        return Response({
            "detail": (
                "Referral code applied. ₹200 and ₹100 promotional credits are issued "
                "only after the first eligible booking is completed."
            ),
            "referral_id": referral.pk,
            "new_customer_credit": "100.00",
            "referrer_reward": "200.00",
            "minimum_original_service_charge": "500.00",
            "status": Referral.RewardStatus.PENDING,
        }, status=status.HTTP_201_CREATED)


class AccountDeletionRequestView(APIView):
    """Record a deletion request without destroying financial or booking history."""

    permission_classes = [IsAuthenticated]

    def get(self, request):
        item = AccountDeletionRequest.objects.filter(user=request.user).first()
        if item is None:
            return Response({"has_request": False})

        from .deletion import get_account_deletion_obligations
        obligations = get_account_deletion_obligations(request.user)
        for field, value in obligations.items():
            setattr(item, field, value)
        if item.status in (
            AccountDeletionRequest.Status.REQUESTED,
            AccountDeletionRequest.Status.UNDER_REVIEW,
        ):
            item.status = (
                AccountDeletionRequest.Status.UNDER_REVIEW
                if obligations["has_active_bookings"] or obligations["has_financial_obligations"]
                else AccountDeletionRequest.Status.REQUESTED
            )
        item.save(update_fields=[
            "has_active_bookings",
            "has_financial_obligations",
            "active_booking_count",
            "status",
            "updated_at",
        ])
        return Response({
            "has_request": True,
            "id": item.pk,
            "status": item.status,
            "reason": item.reason,
            "detail": (
                "Your account deletion request was cancelled. Your AIRway account remains active."
                if item.status == AccountDeletionRequest.Status.CANCELLED
                else "Your account has been closed."
                if item.status == AccountDeletionRequest.Status.COMPLETED
                else "Your deletion request was not approved. Contact AIRway support for details."
                if item.status == AccountDeletionRequest.Status.REJECTED
                else "Resolve active bookings or disputes before account closure."
                if obligations["has_active_bookings"]
                else "Settle wallet funds, pending payments or refunds before account closure."
                if obligations["has_financial_obligations"]
                else "Your request is waiting for AIRway admin review."
            ),
            **obligations,
            "created_at": item.created_at.isoformat(),
            "updated_at": item.updated_at.isoformat(),
            "admin_notes": item.admin_notes,
        })

    @transaction.atomic
    def post(self, request):
        User.objects.select_for_update().get(pk=request.user.pk)
        reason = str(request.data.get("reason", "")).strip()
        if len(reason) > 1000:
            return Response(
                {"reason": "Keep the reason within 1000 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        existing = AccountDeletionRequest.objects.filter(
            user=request.user,
            status__in=(
                AccountDeletionRequest.Status.REQUESTED,
                AccountDeletionRequest.Status.UNDER_REVIEW,
            ),
        ).first()
        if existing:
            current = self.get(request)
            current.status_code = status.HTTP_200_OK
            return current

        from .deletion import get_account_deletion_obligations
        obligations = get_account_deletion_obligations(request.user)
        blocked = obligations["has_active_bookings"] or obligations["has_financial_obligations"]
        item = AccountDeletionRequest.objects.create(
            user=request.user,
            status=(
                AccountDeletionRequest.Status.UNDER_REVIEW
                if blocked
                else AccountDeletionRequest.Status.REQUESTED
            ),
            reason=reason,
            **obligations,
        )
        return Response({
            "detail": (
                "Your request is recorded. It will be reviewed after active bookings or disputes are resolved."
                if obligations["has_active_bookings"]
                else "Your account deletion request has been submitted for review."
                if not obligations["has_financial_obligations"]
                else "Your request is recorded. Outstanding wallet funds or reservations must be settled before closure."
            ),
            "id": item.pk,
            "status": item.status,
            **obligations,
        }, status=status.HTTP_201_CREATED)

    @transaction.atomic
    def delete(self, request):
        item = AccountDeletionRequest.objects.select_for_update().filter(
            user=request.user,
            status__in=(
                AccountDeletionRequest.Status.REQUESTED,
                AccountDeletionRequest.Status.UNDER_REVIEW,
            ),
        ).first()
        if item is None:
            return Response(
                {"detail": "There is no active account deletion request to cancel."},
                status=status.HTTP_404_NOT_FOUND,
            )

        item.status = AccountDeletionRequest.Status.CANCELLED
        item.reviewed_at = timezone.now()
        item.save(update_fields=["status", "reviewed_at", "updated_at"])
        return Response({
            "detail": "Your account deletion request has been cancelled. Your AIRway account remains active.",
            "status": item.status,
        })


class AccountProfileView(APIView):
    """Update the shared account identity used in customer and worker modes."""

    permission_classes = [IsAuthenticated]
    parser_classes = [JSONParser, FormParser, MultiPartParser]

    def patch(self, request):
        serializer = AccountProfileUpdateSerializer(
            request.user,
            data=request.data,
            partial=True,
            context={"request": request},
        )
        serializer.is_valid(raise_exception=True)
        previous_photo = request.user.photo
        user = serializer.save()
        if previous_photo and previous_photo.name != (user.photo.name if user.photo else ""):
            previous_photo.delete(save=False)
        photo_url = request.build_absolute_uri(user.photo.url) if user.photo else None
        return Response({
            "id": user.id,
            "name": user.name,
            "email": user.email,
            "phone": user.phone,
            "gender": user.gender,
            "photo_url": photo_url,
            "profile_complete": bool(user.name and user.name.strip()),
        })


class ChangePasswordView(APIView):
    permission_classes = [IsAuthenticated]

    @transaction.atomic
    def post(self, request):
        serializer = ChangePasswordSerializer(data=request.data, context={'request': request})
        if not serializer.is_valid():
            errors = serializer.errors
            error_msg = next(iter(errors.values()))[0] if errors else "Invalid data."
            if isinstance(error_msg, list):
                error_msg = error_msg[0]
            return Response({"error": error_msg}, status=status.HTTP_400_BAD_REQUEST)
        user = request.user
        user.set_password(serializer.validated_data['new_password'])
        user.last_password_change = timezone.now()
        user.save(update_fields=["password", "last_password_change", "updated_at"])
        user.devices.all().delete()
        return Response({"message": "Password changed successfully."})


class ProfileCompletionView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        serializer = ProfileCompletionSerializer(data=request.data, context={'request': request})
        if not serializer.is_valid():
            errors = serializer.errors
            error_msg = next(iter(errors.values()))[0] if errors else "Invalid data."
            if isinstance(error_msg, list):
                error_msg = error_msg[0]
            return Response({"error": error_msg}, status=status.HTTP_400_BAD_REQUEST)
        user = request.user
        user.name = serializer.validated_data['name']
        user.email = serializer.validated_data.get('email', '') or ''
        if 'gender' in serializer.validated_data and serializer.validated_data['gender']:
            user.gender = serializer.validated_data['gender']
        user.save(update_fields=['name', 'email', 'gender'])
        return Response({
            "message": "Profile completed successfully.",
            "user": {
                "id": user.id,
                "phone": user.phone,
                "name": user.name,
                "email": user.email,
                "active_mode": user.active_mode,
            },
            "profile_complete": True,
        })


class PinCoverageView(APIView):
    """Preview a pin without saving an address or exposing workers' locations."""
    permission_classes = [IsAuthenticated]

    def post(self, request):
        from apps.core.coverage import resolve_active_zone, valid_pin
        lat, lng = request.data.get("latitude"), request.data.get("longitude")
        if not valid_pin(lat, lng):
            return Response({"detail": "Choose a valid map pin."}, status=400)
        zone = resolve_active_zone(latitude=lat, longitude=lng)
        return Response({
            "is_serviceable": bool(zone),
            "zone_id": zone.pk if zone else None,
            "zone_name": zone.name if zone else None,
            "city_name": zone.city.name if zone else None,
        }, headers={"Cache-Control": "private, no-store"})


class CityListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        cities = City.objects.filter(is_active=True, booking_enabled=True).order_by("name")

        return Response([
            {
                "id": city.id,
                "name": city.name,
                "state": city.state,
            }
            for city in cities
        ])


class ZoneListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        city_id = request.query_params.get("city_id")

        from apps.core.coverage import active_zones, zone_configured
        zones = active_zones()

        # Filter by city if provided
        if city_id:
            if not city_id.isascii() or not city_id.isdecimal():
                return Response(
                    {"error": "A valid city_id is required."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            zones = zones.filter(city_id=int(city_id))

        zones = zones.order_by("city", "name")

        return Response([
            {
                "id": zone.id,
                "name": zone.name,
                "city_id": zone.city_id,
                "city_name": zone.city.name,
                "latitude": str(zone.latitude) if zone.latitude is not None else None,
                "longitude": str(zone.longitude) if zone.longitude is not None else None,
                "boundary": zone.boundary,
                "coverage_radius_meters": zone.coverage_radius_meters if zone.boundary == Zone.Boundary.RADIUS else None,
            }
            for zone in zones if zone_configured(zone)
        ])


class ResetPasswordView(APIView):
    permission_classes = [AllowAny]
    authentication_classes = []
    throttle_classes = [PhoneProofThrottle]

    def post(self, request):
        phone, auth_time = _verified_phone(request)
        with transaction.atomic():
            user = User.objects.select_for_update().filter(
                phone=phone, is_active=True, is_staff=False, is_superuser=False,
            ).first()
            if user is None or (user.last_password_change and auth_time <= user.last_password_change.timestamp()):
                return Response({"error": "Cannot reset this account. Verify again or contact support."}, status=400)
            serializer = ResetPasswordSerializer(data=request.data, context={"user": user})
            if not serializer.is_valid():
                return Response({"error": next(iter(serializer.errors.values()))[0]}, status=400)
            user.set_password(serializer.validated_data["new_password"])
            user.last_password_change = timezone.now()
            user.save(update_fields=["password", "last_password_change", "updated_at"])
            user.devices.all().delete()
        return Response({"message": "Password updated. Sign in again."})


class AddressListView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        addresses = (
            Address.objects.filter(
                user=request.user,
                deleted_at__isnull=True,
            )
            .select_related("zone", "zone__city")
            .order_by("-is_default", "-created_at")
        )

        return Response(
            AddressSerializer(addresses, many=True).data
        )

    def post(self, request):
        serializer = AddressCreateSerializer(
            data=request.data
        )
        serializer.is_valid(raise_exception=True)

        with transaction.atomic():
            User.objects.select_for_update().get(
                pk=request.user.pk
            )

            has_address = Address.objects.filter(
                user=request.user,
                deleted_at__isnull=True,
            ).exists()

            address = serializer.save(
                user=request.user,
                is_default=not has_address,
            )

        return Response(
            AddressSerializer(address).data,
            status=status.HTTP_201_CREATED,
        )


class AddressDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def patch(self, request, address_id):
        with transaction.atomic():
            User.objects.select_for_update().get(
                pk=request.user.pk
            )

            address = Address.objects.filter(
                pk=address_id,
                user=request.user,
                deleted_at__isnull=True,
            ).first()

            if address is None:
                return Response(
                    {"error": "Address not found."},
                    status=status.HTTP_404_NOT_FOUND,
                )

            serializer = AddressCreateSerializer(
                address,
                data=request.data,
                partial=True,
            )
            serializer.is_valid(raise_exception=True)
            serializer.save()

        return Response(
            AddressSerializer(address).data
        )

    def delete(self, request, address_id):
        with transaction.atomic():
            User.objects.select_for_update().get(
                pk=request.user.pk
            )

            address = Address.objects.filter(
                pk=address_id,
                user=request.user,
                deleted_at__isnull=True,
            ).first()

            if address is None:
                return Response(
                    {"error": "Address not found."},
                    status=status.HTTP_404_NOT_FOUND,
                )

            was_default = address.is_default

            address.deleted_at = timezone.now()
            address.is_default = False
            address.save(
                update_fields=[
                    "deleted_at",
                    "is_default",
                    "updated_at",
                ]
            )

            if was_default:
                next_address = (
                    Address.objects.filter(
                        user=request.user,
                        deleted_at__isnull=True,
                    )
                    .order_by("-created_at")
                    .first()
                )

                if next_address is not None:
                    next_address.is_default = True
                    next_address.save(
                        update_fields=[
                            "is_default",
                            "updated_at",
                        ]
                    )

        return Response(
            status=status.HTTP_204_NO_CONTENT
        )


class SetDefaultAddressView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, address_id):
        with transaction.atomic():
            User.objects.select_for_update().get(
                pk=request.user.pk
            )

            address = Address.objects.filter(
                pk=address_id,
                user=request.user,
                deleted_at__isnull=True,
            ).first()

            if address is None:
                return Response(
                    {"error": "Address not found."},
                    status=status.HTTP_404_NOT_FOUND,
                )

            Address.objects.filter(
                user=request.user,
                deleted_at__isnull=True,
                is_default=True,
            ).exclude(
                pk=address.pk
            ).update(
                is_default=False
            )

            if not address.is_default:
                address.is_default = True
                address.save(
                    update_fields=[
                        "is_default",
                        "updated_at",
                    ]
                )

        return Response(
            AddressSerializer(address).data
        )

class LocationSearchView(APIView):
    permission_classes = [IsAuthenticated]

    @staticmethod
    def normalize(text):
        return re.sub(
            r"\s+",
            " ",
            re.sub(r"[^\w\s]", " ", text.casefold()),
        ).strip()

    def get(self, request):
        query = request.query_params.get("q", "").strip()

        if len(query) < 2 or len(query) > 150:
            return Response(
                {"error": "Enter 2 to 150 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        normalized_query = self.normalize(query)
        results = []

        from apps.core.coverage import active_zones, zone_configured
        for zone in active_zones():
            if not zone_configured(zone):
                continue
            name = self.normalize(zone.name)
            full_name = self.normalize(
                f"{zone.name} {zone.city.name} {zone.city.state}"
            )

            if normalized_query in name:
                score = 1.0
            elif normalized_query in full_name:
                score = 0.95
            else:
                score = SequenceMatcher(
                    None, normalized_query, name
                ).ratio()

                score = max(
                    score,
                    SequenceMatcher(
                        None, normalized_query, full_name
                    ).ratio(),
                )

            if score < 0.55:
                continue

            results.append({
                "id": zone.id,
                "type": "zone",
                "name": zone.name,
                "display_name": (
                    f"{zone.name}, {zone.city.name}, "
                    f"{zone.city.state}"
                ),
                "city_id": zone.city_id,
                "zone_id": zone.id,
                "score": round(score, 3),
                "latitude": (
                    float(zone.latitude)
                    if zone.latitude is not None else None
                ),
                "longitude": (
                    float(zone.longitude)
                    if zone.longitude is not None else None
                ),
            })

        cities = City.objects.filter(is_active=True, booking_enabled=True)

        for city in cities:
            name = self.normalize(city.name)

            score = (
                1.0
                if normalized_query in name
                else SequenceMatcher(
                    None, normalized_query, name
                ).ratio()
            )

            if score < 0.55:
                continue

            results.append({
                "id": city.id,
                "type": "city",
                "name": city.name,
                "display_name": f"{city.name}, {city.state}",
                "city_id": city.id,
                "zone_id": None,
                "score": round(score, 3),
            })

        results.sort(
            key=lambda item: item["score"],
            reverse=True,
        )

        return Response({
            "results": results[:10],
        })

class GeoapifyAutocompleteView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        query = request.query_params.get("q", "").strip()

        if len(query) < 3 or len(query) > 150:
            return Response(
                {"error": "Enter 3 to 150 characters."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        api_key = os.environ.get("GEOAPIFY_API_KEY")

        if not api_key:
            return Response(
                {"error": "Location search is not configured."},
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )

        params = {
            "text": query,
            "format": "json",
            "filter": "countrycode:in",
            "limit": 7,
            "lang": "en",
            "apiKey": api_key,
        }

        # Optional location bias: prefer results near the map.
        lat_text = request.query_params.get("lat")
        lon_text = request.query_params.get("lon")

        if lat_text is not None or lon_text is not None:
            try:
                latitude = float(lat_text)
                longitude = float(lon_text)

                if (
                    not -90 <= latitude <= 90
                    or not -180 <= longitude <= 180
                ):
                    raise ValueError

                params["bias"] = (
                    f"proximity:{longitude},{latitude}"
                )
            except (TypeError, ValueError):
                return Response(
                    {"error": "Invalid map coordinates."},
                    status=status.HTTP_400_BAD_REQUEST,
                )

        # Cache repeated searches to reduce external requests.
        from hashlib import sha256

        cache_params = {
            k: v for k, v in params.items()
            if k != "apiKey"
        }

        cache_key = "geoapify:" + sha256(
            json.dumps(
                cache_params,
                sort_keys=True,
            ).encode("utf-8")
        ).hexdigest()

        cached = cache.get(cache_key)

        if cached is not None:
            return Response({"results": cached})

        url = (
            "https://api.geoapify.com/v1/geocode/autocomplete?"
            + urlencode(params)
        )

        upstream_request = Request(
            url,
            headers={
                "Accept": "application/json",
                "User-Agent": "AIRway-Backend/1.0",
            },
        )

        try:
            with urlopen(upstream_request, timeout=8) as upstream:
                data = json.load(upstream)

        except (HTTPError, URLError, TimeoutError, ValueError):
            return Response(
                {"error": "Location search is temporarily unavailable."},
                status=status.HTTP_503_SERVICE_UNAVAILABLE,
            )

        results = []

        for item in data.get("results", []):
            if not isinstance(item, dict):
                continue

            latitude = item.get("lat")
            longitude = item.get("lon")
            label = item.get("formatted")

            if (
                not isinstance(latitude, (int, float))
                or not isinstance(longitude, (int, float))
                or not isinstance(label, str)
                or not label.strip()
            ):
                continue

            results.append({
                "type": "external",
                "name": label,
                "latitude": latitude,
                "longitude": longitude,
                "city": item.get("city"),
                "postcode": item.get("postcode"),
            })

        cache.set(cache_key, results, timeout=300)

        return Response({"results": results})

class SwitchModeView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request):
        user = request.user
        mode = request.data.get('mode')

        if mode not in [User.Mode.CUSTOMER, User.Mode.WORKER]:
            return Response(
                {"error": "Invalid mode. Must be 'customer' or 'worker'."},
                status=status.HTTP_400_BAD_REQUEST,
            )

        if mode == User.Mode.WORKER:
            if not hasattr(user, 'worker_profile'):
                return Response(
                    {"error": "You must have an approved worker profile to switch to worker mode."},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            try:
                profile = user.worker_profile
                if profile.status != WorkerProfile.Status.APPROVED:
                    return Response(
                        {"error": f"Your worker profile is not approved yet. Status: {profile.status}."},
                        status=status.HTTP_400_BAD_REQUEST,
                    )
            except WorkerProfile.DoesNotExist:
                return Response(
                    {"error": "Worker profile not found. Apply to become a worker first."},
                    status=status.HTTP_404_NOT_FOUND,
                )

        user.active_mode = mode
        user.save(update_fields=['active_mode'])

        return Response({
            "message": "Mode switched successfully.",
            "active_mode": user.active_mode,
        })


class LocationReverseView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        import math

        try:
            lat = float(request.query_params["lat"])
            lon = float(request.query_params["lon"])
        except (KeyError, TypeError, ValueError):
            return Response(
                {"error": "Valid coordinates are required."},
                status=400,
            )

        if not (
            math.isfinite(lat)
            and math.isfinite(lon)
            and -90 <= lat <= 90
            and -180 <= lon <= 180
        ):
            return Response(
                {"error": "Coordinates are out of range."},
                status=400,
            )

        api_key = os.environ.get("GEOAPIFY_API_KEY")

        if not api_key:
            return Response(
                {"error": "Geocoding is not configured."},
                status=503,
            )

        # Round to approximately 11 m to reduce repeated
        # requests when the map moves by tiny amounts.
        key = f"airway:reverse:{lat:.4f}:{lon:.4f}"

        cached = cache.get(key)
        if cached is not None:
            return Response(cached)

        params = urlencode({
            "lat": lat,
            "lon": lon,
            "format": "json",
            "lang": "en",
            "limit": 1,
            "apiKey": api_key,
        })

        req = Request(
            "https://api.geoapify.com/v1/geocode/reverse?"
            + params,
            headers={
                "Accept": "application/json",
                "User-Agent": "AIRway-Backend/1.0",
            },
        )

        try:
            with urlopen(req, timeout=8) as upstream:
                payload = json.load(upstream)
        except (HTTPError, URLError, TimeoutError, ValueError):
            return Response(
                {"error": "Address lookup temporarily unavailable."},
                status=503,
            )

        results = payload.get("results", [])
        place = results[0] if results else {}

        if not isinstance(place, dict):
            place = {}

        result = {
            "formatted": place.get("formatted") or "",
            "address_line1": place.get("address_line1") or "",
            "address_line2": place.get("address_line2") or "",
            "city": place.get("city") or "",
            "state": place.get("state") or "",
            "postcode": place.get("postcode") or "",
            "latitude": lat,
            "longitude": lon,
        }

        cache.set(key, result, timeout=3600)
        return Response(result)


class FavoriteServiceListCreateView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        favorites = FavoriteService.objects.filter(
            user=request.user,
        ).select_related("service", "service__category")
        service_id = request.query_params.get("service_id")
        if service_id:
            if not service_id.isdigit():
                return Response(
                    {"service_id": ["Enter a valid service ID."]},
                    status=status.HTTP_400_BAD_REQUEST,
                )
            favorites = favorites.filter(service_id=int(service_id))
        return Response(
            FavoriteServiceSerializer(
                favorites, many=True, context={"request": request}
            ).data
        )

    def post(self, request):
        service_id = request.data.get("service_id")
        try:
            service_id = int(service_id)
        except (TypeError, ValueError):
            return Response(
                {"service_id": ["A valid service ID is required."]},
                status=status.HTTP_400_BAD_REQUEST,
            )
        service = Service.objects.filter(
            pk=service_id,
            is_active=True,
            category__is_active=True,
        ).first()
        if service is None:
            return Response(
                {"detail": "This service is not available to save."},
                status=status.HTTP_404_NOT_FOUND,
            )
        favorite, created = FavoriteService.objects.get_or_create(
            user=request.user,
            service=service,
        )
        return Response(
            FavoriteServiceSerializer(favorite, context={"request": request}).data,
            status=status.HTTP_201_CREATED if created else status.HTTP_200_OK,
        )


class FavoriteServiceDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def delete(self, request, favorite_id):
        deleted, _ = FavoriteService.objects.filter(
            user=request.user,
            pk=favorite_id,
        ).delete()
        if not deleted:
            return Response(
                {"detail": "Favorite not found."},
                status=status.HTTP_404_NOT_FOUND,
            )
        return Response(status=status.HTTP_204_NO_CONTENT)


class CustomerVehicleListCreateView(APIView):
    permission_classes = [IsAuthenticated]

    def get(self, request):
        vehicles = CustomerVehicle.objects.filter(user=request.user).select_related("vehicle_model__make")
        serializer = CustomerVehicleSerializer(vehicles, many=True, context={"request": request})
        return Response(serializer.data)

    def post(self, request):
        serializer = CustomerVehicleSerializer(data=request.data, context={"request": request})
        serializer.is_valid(raise_exception=True)
        with transaction.atomic():
            if serializer.validated_data.get("is_default"):
                CustomerVehicle.objects.filter(user=request.user, is_default=True).update(is_default=False)
            vehicle = serializer.save(user=request.user)
        return Response(
            CustomerVehicleSerializer(vehicle, context={"request": request}).data,
            status=status.HTTP_201_CREATED,
        )


class CustomerVehicleDetailView(APIView):
    permission_classes = [IsAuthenticated]

    def patch(self, request, vehicle_id):
        vehicle = CustomerVehicle.objects.filter(user=request.user, pk=vehicle_id).select_related("vehicle_model__make").first()
        if vehicle is None:
            return Response({"detail": "Vehicle not found."}, status=status.HTTP_404_NOT_FOUND)
        serializer = CustomerVehicleSerializer(vehicle, data=request.data, partial=True, context={"request": request})
        serializer.is_valid(raise_exception=True)
        with transaction.atomic():
            if serializer.validated_data.get("is_default"):
                CustomerVehicle.objects.filter(user=request.user, is_default=True).exclude(pk=vehicle.pk).update(is_default=False)
            vehicle = serializer.save()
        return Response(CustomerVehicleSerializer(vehicle, context={"request": request}).data)

    def delete(self, request, vehicle_id):
        deleted, _ = CustomerVehicle.objects.filter(user=request.user, pk=vehicle_id).delete()
        if not deleted:
            return Response({"detail": "Vehicle not found."}, status=status.HTTP_404_NOT_FOUND)
        return Response(status=status.HTTP_204_NO_CONTENT)


class SetDefaultCustomerVehicleView(APIView):
    permission_classes = [IsAuthenticated]

    def post(self, request, vehicle_id):
        vehicle = CustomerVehicle.objects.filter(user=request.user, pk=vehicle_id).first()
        if vehicle is None:
            return Response({"detail": "Vehicle not found."}, status=status.HTTP_404_NOT_FOUND)
        with transaction.atomic():
            CustomerVehicle.objects.filter(user=request.user, is_default=True).update(is_default=False)
            vehicle.is_default = True
            vehicle.save(update_fields=["is_default", "updated_at"])
        return Response(CustomerVehicleSerializer(
            vehicle, context={"request": request}
        ).data)
