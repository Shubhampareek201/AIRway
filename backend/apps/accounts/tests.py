
from io import BytesIO
from unittest.mock import patch

from PIL import Image
from django.core.files.uploadedfile import SimpleUploadedFile
from django.contrib.auth import get_user_model

from rest_framework import status
from rest_framework.test import APITestCase
from rest_framework.test import APIClient

from apps.core.models import City, Zone
from apps.workers.models import WorkerProfile
from apps.catalog.models import Category, Service, VehicleMake, VehicleModel
from .models import Address, CustomerVehicle, FavoriteService


User = get_user_model()


class CurrentUserAPITest(APITestCase):
    """Test authenticated user profile endpoint."""

    def setUp(self):
        self.user = User.objects.create_user(
            phone="+919876543210",
            name="Test User",
            email="test@example.com"
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_authenticated_user_profile(self):
        """Should return user profile for authenticated user."""
        response = self.client.get("/api/v1/auth/me/")

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["id"], self.user.id)
        self.assertEqual(response.data["phone"], "+919876543210")
        self.assertEqual(response.data["name"], "Test User")
        self.assertEqual(response.data["email"], "test@example.com")
        self.assertTrue(response.data["profile_complete"])

    def test_user_profile_incomplete_no_name(self):
        """Should show profile_complete false for user without name."""
        user_no_name = User.objects.create_user(phone="+919876543211")
        self.client.force_authenticate(user=user_no_name)

        response = self.client.get("/api/v1/auth/me/")

        self.assertEqual(response.status_code, 200)
        self.assertFalse(response.data["profile_complete"])

    def test_unauthenticated_me_endpoint(self):
        """Should return 401 for unauthenticated request."""
        self.client.force_authenticate(user=None)

        response = self.client.get("/api/v1/auth/me/")

        self.assertEqual(response.status_code, 401)


class AccountProfileUpdateAPITest(APITestCase):
    def setUp(self):
        self.user = User.objects.create_user(
            phone="+919876543210",
            name="Original Name",
            email="original@example.com",
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

    def test_update_account_name_email_and_gender(self):
        response = self.client.patch(
            "/api/v1/auth/profile/",
            {
                "name": "Updated Name",
                "email": "updated@example.com",
                "gender": User.Gender.OTHER,
            },
            format="json",
        )

        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.user.refresh_from_db()
        self.assertEqual(self.user.name, "Updated Name")
        self.assertEqual(self.user.email, "updated@example.com")
        self.assertEqual(self.user.gender, User.Gender.OTHER)
        self.assertEqual(response.data["phone"], self.user.phone)

    def test_account_profile_rejects_duplicate_email(self):
        User.objects.create_user(
            phone="+919876543211",
            email="taken@example.com",
        )
        response = self.client.patch(
            "/api/v1/auth/profile/",
            {"email": "TAKEN@example.com"},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
        self.user.refresh_from_db()
        self.assertEqual(self.user.email, "original@example.com")

    def test_account_profile_does_not_allow_phone_change(self):
        response = self.client.patch(
            "/api/v1/auth/profile/",
            {"phone": "+919876543212"},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.user.refresh_from_db()
        self.assertEqual(self.user.phone, "+919876543210")

    def test_account_profile_accepts_valid_photo_upload(self):
        image = Image.new("RGB", (2, 2), color="green")
        buffer = BytesIO()
        image.save(buffer, format="PNG")
        upload = SimpleUploadedFile(
            "profile.png",
            buffer.getvalue(),
            content_type="image/png",
        )

        response = self.client.patch(
            "/api/v1/auth/profile/",
            {"photo": upload},
            format="multipart",
        )

        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        self.user.refresh_from_db()
        self.assertTrue(self.user.photo)
        self.assertTrue(response.data["photo_url"].endswith(self.user.photo.url))

    def test_account_profile_requires_authentication(self):
        self.client.force_authenticate(user=None)
        response = self.client.patch(
            "/api/v1/auth/profile/",
            {"name": "Not allowed"},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_401_UNAUTHORIZED)


class LoginAPITest(APITestCase):
    """Test login endpoint authentication."""

    def setUp(self):
        self.user = User.objects.create_user(
            phone="+919876543210",
            password="validpassword123"
        )
        self.client = APIClient()

    def test_login_with_valid_credentials(self):
        """Should return tokens and user data on successful login."""
        response = self.client.post("/api/v1/auth/login/", {
            "phone": "+919876543210",
            "password": "validpassword123"
        }, format="json")

        self.assertEqual(response.status_code, 200)
        self.assertIn("access", response.data)
        self.assertIn("refresh", response.data)
        self.assertIn("user", response.data)
        self.assertEqual(response.data["user"]["phone"], "+919876543210")

    def test_login_with_invalid_password(self):
        """Should return 400 for invalid password."""
        response = self.client.post("/api/v1/auth/login/", {
            "phone": "+919876543210",
            "password": "wrongpassword"
        }, format="json")

        self.assertEqual(response.status_code, 400)

    def test_login_with_nonexistent_user(self):
        """Should return 400 for nonexistent user."""
        response = self.client.post("/api/v1/auth/login/", {
            "phone": "+919999999999",
            "password": "anypassword"
        }, format="json")

        self.assertEqual(response.status_code, 400)


class FavoriteServiceAPITests(APITestCase):
    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543210")
        self.other_user = User.objects.create_user(phone="+919876543211")
        self.category = Category.objects.create(
            title="Electrical",
            slug="electrical",
        )
        self.service = Service.objects.create(
            category=self.category,
            title="Fan repair",
        )
        self.client.force_authenticate(user=self.user)

    def test_add_favorite_is_idempotent_and_listed(self):
        first = self.client.post(
            "/api/v1/auth/favorites/",
            {"service_id": self.service.id},
            format="json",
        )
        second = self.client.post(
            "/api/v1/auth/favorites/",
            {"service_id": self.service.id},
            format="json",
        )

        self.assertEqual(first.status_code, status.HTTP_201_CREATED)
        self.assertEqual(second.status_code, status.HTTP_200_OK)
        self.assertEqual(FavoriteService.objects.filter(user=self.user).count(), 1)

        listed = self.client.get("/api/v1/auth/favorites/")
        self.assertEqual(listed.status_code, status.HTTP_200_OK)
        self.assertEqual(len(listed.data), 1)
        self.assertEqual(listed.data[0]["service_id"], self.service.id)

    def test_filter_favorites_by_service_id(self):
        favorite = FavoriteService.objects.create(
            user=self.user,
            service=self.service,
        )
        response = self.client.get(
            f"/api/v1/auth/favorites/?service_id={self.service.id}"
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertEqual([item["id"] for item in response.data], [favorite.id])

    def test_delete_favorite_permanently_removes_only_own_record(self):
        favorite = FavoriteService.objects.create(
            user=self.user,
            service=self.service,
        )
        response = self.client.delete(
            f"/api/v1/auth/favorites/{favorite.id}/"
        )
        self.assertEqual(response.status_code, status.HTTP_204_NO_CONTENT)
        self.assertFalse(FavoriteService.objects.filter(pk=favorite.pk).exists())

    def test_user_cannot_delete_another_users_favorite(self):
        favorite = FavoriteService.objects.create(
            user=self.other_user,
            service=self.service,
        )
        response = self.client.delete(
            f"/api/v1/auth/favorites/{favorite.id}/"
        )
        self.assertEqual(response.status_code, status.HTTP_404_NOT_FOUND)
        self.assertTrue(FavoriteService.objects.filter(pk=favorite.pk).exists())

    def test_inactive_service_cannot_be_favorited(self):
        self.service.is_active = False
        self.service.save(update_fields=["is_active"])
        response = self.client.post(
            "/api/v1/auth/favorites/",
            {"service_id": self.service.id},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_404_NOT_FOUND)



class AddressAPITests(APITestCase):

    def setUp(self):
        self.user = User.objects.create_user(
            phone="+919876543210",
        )
        self.other_user = User.objects.create_user(
            phone="+919876543211",
        )

        self.city = City.objects.create(
            name="Rawatbhata",
            state="Rajasthan",
        )
        self.zone = Zone.objects.create(
            city=self.city,
            name="Anukiran Colony",
        )

        self.client.force_authenticate(user=self.user)

        self.list_url = "/api/v1/auth/addresses/"

        self.address_data = {
            "label": "home",
            "house_details": "House 12",
            "landmark": "Near Main Market",
            "full_address": "Anukiran Colony, Rawatbhata",
            "latitude": "24.930000",
            "longitude": "75.590000",
            "zone": self.zone.id,
        }

    def create_address(self):
        response = self.client.post(
            self.list_url,
            self.address_data,
            format="json",
        )
        self.assertEqual(
            response.status_code,
            status.HTTP_201_CREATED,
            response.data,
        )
        return response.data

    def test_create_and_list_addresses(self):
        created = self.create_address()

        self.assertTrue(created["is_default"])

        response = self.client.get(self.list_url)

        self.assertEqual(response.status_code, 200)
        self.assertEqual(len(response.data), 1)

    def test_update_address(self):
        created = self.create_address()

        response = self.client.patch(
            f"{self.list_url}{created['id']}/",
            {"landmark": "Near Hospital"},
            format="json",
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(
            response.data["landmark"],
            "Near Hospital",
        )

    def test_set_default_address(self):
        first = self.create_address()

        second_data = {
            **self.address_data,
            "label": "work",
            "house_details": "Office 5",
        }

        response = self.client.post(
            self.list_url,
            second_data,
            format="json",
        )
        self.assertEqual(response.status_code, 201)

        second_id = response.data["id"]

        response = self.client.post(
            f"{self.list_url}{second_id}/set-default/",
        )

        self.assertEqual(response.status_code, 200)

        self.assertTrue(
            Address.objects.get(pk=second_id).is_default
        )
        self.assertFalse(
            Address.objects.get(pk=first["id"]).is_default
        )

    def test_soft_delete_address(self):
        created = self.create_address()

        response = self.client.delete(
            f"{self.list_url}{created['id']}/"
        )

        self.assertEqual(response.status_code, 204)

        address = Address.objects.get(pk=created["id"])

        self.assertIsNotNone(address.deleted_at)
        self.assertFalse(address.is_default)

        response = self.client.get(self.list_url)
        self.assertEqual(len(response.data), 0)

    def test_cannot_access_another_users_address(self):
        other_address = Address.objects.create(
            user=self.other_user,
            label="home",
            house_details="House 99",
            landmark="Near Park",
            full_address="Rawatbhata",
            zone=self.zone,
        )

        url = f"{self.list_url}{other_address.id}/"

        self.assertEqual(
            self.client.patch(
                url,
                {"landmark": "Changed"},
                format="json",
            ).status_code,
            404,
        )

        self.assertEqual(
            self.client.delete(url).status_code,
            404,
        )

        self.assertEqual(
            self.client.post(
                f"{url}set-default/"
            ).status_code,
            404,
        )

    def test_invalid_coordinates_rejected(self):
        invalid_data = {
            **self.address_data,
            "latitude": "100.000000",
        }

        response = self.client.post(
            self.list_url,
            invalid_data,
            format="json",
        )

        self.assertEqual(response.status_code, 400)

    def test_address_can_be_saved_when_zone_is_inactive(self):
        # Address-book storage is independent of service coverage. The address
        # remains available to the customer, but its zone is unresolved so the
        # booking flow can correctly report that service is not available there.
        self.zone.is_active = False
        self.zone.save()

        response = self.client.post(
            self.list_url,
            self.address_data,
            format="json",
        )

        self.assertEqual(response.status_code, 201, response.data)
        self.assertIsNone(response.data.get("zone"))

    def test_unauthenticated_address_access_denied(self):
        self.client.force_authenticate(user=None)

        response = self.client.get(self.list_url)

        self.assertEqual(response.status_code, 401)


class SwitchModeTest(APITestCase):
    """Test mode switching endpoint."""

    def setUp(self):
        self.customer = User.objects.create_user(
            phone="+919876543210",
            name="Customer User",
        )
        self.worker_user = User.objects.create_user(
            phone="+919876543211",
            name="Worker User",
        )
        self.client = APIClient()

    def test_switch_to_worker_mode_rejects_without_approved_profile(self):
        """Should reject mode switch to worker without approved profile."""
        self.client.force_authenticate(user=self.customer)

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)

    def test_switch_to_worker_mode_with_approved_profile(self):
        """Should allow mode switch with approved worker profile."""
        worker_profile = WorkerProfile.objects.create(
            user=self.worker_user,
            status=WorkerProfile.Status.APPROVED,
        )
        self.worker_user.active_mode = User.Mode.CUSTOMER
        self.worker_user.save()

        self.client.force_authenticate(user=self.worker_user)

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["active_mode"], "worker")

        self.worker_user.refresh_from_db()
        self.assertEqual(self.worker_user.active_mode, "worker")

    def test_switch_to_customer_mode_from_worker(self):
        """Should allow switching back to customer mode."""
        self.customer.active_mode = User.Mode.WORKER
        self.customer.save()

        self.client.force_authenticate(user=self.customer)

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "customer"},
            format="json",
        )

        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["active_mode"], "customer")

    def test_invalid_mode_rejected(self):
        """Should reject invalid mode values."""
        self.client.force_authenticate(user=self.customer)

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "invalid_mode"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)

    def test_unauthenticated_switch_mode_denied(self):
        """Should deny unauthenticated requests."""
        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 401)


class WorkerApplicationTest(APITestCase):
    """Test worker application flow including photo upload."""

    def setUp(self):
        self.user = User.objects.create_user(
            phone="+919876543210",
            name="Test Worker",
        )
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)

        # Create test city, category, service, and zone
        from apps.core.models import City

        self.city = City.objects.create(
            name="Test City",
            state="Test State",
            is_active=True,
        )
        self.category = Category.objects.create(
            title="Test Category",
            slug="test-category",
            is_active=True,
        )
        self.service = Service.objects.create(
            category=self.category,
            title="Test Service",
            is_active=True,
        )
        self.zone = Zone.objects.create(
            name="Test Zone",
            city=self.city,
            is_active=True,
        )

    def _application_payload(self, photo):
        import json

        return {
            "name": "Test Worker",
            "email": "worker@example.com",
            "gender": WorkerProfile.Gender.MALE,
            "experience_years": "0",
            "services": [self.service.id],
            "service_capabilities": json.dumps({str(self.service.id): []}),
            "service_experience_years": json.dumps({str(self.service.id): 0}),
            "zones": [self.zone.id],
            "residential_address": "12 Test Street, Rawatbhata",
            "latitude": "24.930000", "longitude": "75.590000",
            "schedule": json.dumps({"0": {"start": "09:00", "end": "18:00"}}),
            "profile_photo": photo,
        }

    def test_worker_application_requires_photo(self):
        """Worker application should require a profile photo."""
        response = self.client.post(
            "/api/v1/workers/apply/",
            {
                "services": [self.service.id],
                "zones": [self.zone.id],
            },
        )

        # Photo is required
        self.assertEqual(response.status_code, 400)
        self.assertIn("profile_photo", response.data)
        # DRF error response structure for ImageField required
        error_msg = str(response.data["profile_photo"])
        self.assertIn("required", error_msg.lower())

    def test_worker_application_with_photo_saves_to_workerd_document(self):
        """Worker application should save the photo to WorkerDocument, not user.photo."""
        from django.core.files.uploadedfile import SimpleUploadedFile
        from apps.workers.models import WorkerDocument

        # Create a proper test image using PIL
        from PIL import Image
        import io

        img = Image.new('RGB', (100, 100), color='red')
        image_io = io.BytesIO()
        img.save(image_io, format='JPEG')
        image_io.seek(0)

        photo = SimpleUploadedFile(
            name="test_photo.jpg",
            content=image_io.read(),
            content_type="image/jpeg",
        )

        response = self.client.post(
            "/api/v1/workers/apply/",
            self._application_payload(photo),
            format="multipart",
        )

        self.assertEqual(response.status_code, 201)

        # Verify photo was NOT saved to user.photo (customer photo preserved)
        user = User.objects.get(phone="+919876543210")
        # user.photo should be empty (not set)
        self.assertFalse(bool(user.photo))

        # Verify photo was saved to WorkerDocument with PHOTO type
        photo_doc = WorkerDocument.objects.filter(
            worker__user=self.user,
            doc_type=WorkerDocument.DocumentType.PHOTO,
        ).first()
        self.assertIsNotNone(photo_doc)
        self.assertEqual(photo_doc.status, WorkerDocument.Status.PENDING)

    def test_customer_photo_is_preserved_when_applying_as_worker(self):
        """Customer's photo should be preserved when applying as worker."""
        from django.core.files.uploadedfile import SimpleUploadedFile
        from apps.workers.models import WorkerDocument
        from PIL import Image
        import io

        # First, set a customer photo on the user
        img = Image.new('RGB', (100, 100), color='blue')
        image_io = io.BytesIO()
        img.save(image_io, format='JPEG')
        image_io.seek(0)

        customer_photo = SimpleUploadedFile(
            name="customer_photo.jpg",
            content=image_io.read(),
            content_type="image/jpeg",
        )
        self.user.photo.save("customer_photo.jpg", customer_photo)
        original_photo_name = self.user.photo.name

        # Now apply as worker with a different photo
        img2 = Image.new('RGB', (100, 100), color='red')
        image_io2 = io.BytesIO()
        img2.save(image_io2, format='JPEG')
        image_io2.seek(0)

        worker_photo = SimpleUploadedFile(
            name="worker_photo.jpg",
            content=image_io2.read(),
            content_type="image/jpeg",
        )

        response = self.client.post(
            "/api/v1/workers/apply/",
            self._application_payload(worker_photo),
            format="multipart",
        )

        self.assertEqual(response.status_code, 201)

        # Verify customer photo is still intact
        self.user.refresh_from_db()
        self.assertEqual(self.user.photo.name, original_photo_name)

    def _create_test_photo(self):
        """Helper to create a test photo file."""
        from django.core.files.uploadedfile import SimpleUploadedFile
        from PIL import Image
        import io

        img = Image.new('RGB', (100, 100), color='red')
        image_io = io.BytesIO()
        img.save(image_io, format='JPEG')
        image_io.seek(0)

        return SimpleUploadedFile(
            name="test_photo.jpg",
            content=image_io.read(),
            content_type="image/jpeg",
        )

    def test_worker_application_creates_pending_profile(self):
        """Worker application should create WorkerProfile with PENDING status."""
        photo = self._create_test_photo()
        response = self.client.post(
            "/api/v1/workers/apply/",
            self._application_payload(photo),
            format="multipart",
        )

        self.assertEqual(response.status_code, 201)
        self.assertEqual(response.data["status"], "pending")

        # Verify WorkerProfile was created
        profile = WorkerProfile.objects.get(user=self.user)
        self.assertEqual(profile.status, WorkerProfile.Status.PENDING)

    def test_worker_cannot_apply_twice(self):
        """User should not be able to apply twice."""
        photo = self._create_test_photo()
        # First application
        response = self.client.post(
            "/api/v1/workers/apply/",
            self._application_payload(photo),
            format="multipart",
        )
        self.assertEqual(response.status_code, 201)

        # Second application should fail
        photo2 = self._create_test_photo()
        response = self.client.post(
            "/api/v1/workers/apply/",
            self._application_payload(photo2),
            format="multipart",
        )
        self.assertEqual(response.status_code, 409)
        self.assertIn("already exists", response.data["detail"].lower())

    def test_rejected_application_shows_reason_on_mode_switch(self):
        """Rejected applications should show rejection reason when trying to switch modes."""
        # Create a rejected profile
        profile = WorkerProfile.objects.create(
            user=self.user,
            status=WorkerProfile.Status.REJECTED,
            rejection_reason="Insufficient documentation",
        )

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn("not approved", response.data["error"].lower())

    def test_pending_application_cannot_switch_mode(self):
        """Pending worker applications cannot switch to worker mode."""
        profile = WorkerProfile.objects.create(
            user=self.user,
            status=WorkerProfile.Status.PENDING,
        )

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn("not approved", response.data["error"].lower())

    def test_current_user_view_shows_worker_profile(self):
        """CurrentUserView should include worker profile details."""
        profile = WorkerProfile.objects.create(
            user=self.user,
            status=WorkerProfile.Status.APPROVED,
            experience_years=3,
            bio="Test bio",
        )

        response = self.client.get("/api/v1/auth/me/")

        self.assertEqual(response.status_code, 200)
        self.assertIn("worker_profile", response.data)
        self.assertEqual(response.data["worker_profile"]["status"], "approved")
        self.assertEqual(response.data["worker_profile"]["experience_years"], 3)
        self.assertEqual(response.data["worker_profile"]["rejection_reason"], "")

    def test_mode_switch_to_worker_rejects_pending_status(self):
        """Customer should not be able to switch to worker mode with PENDING profile."""
        worker_profile = WorkerProfile.objects.create(
            user=self.user,
            status=WorkerProfile.Status.PENDING,
        )
        self.user.active_mode = User.Mode.CUSTOMER
        self.user.save()

        self.client.force_authenticate(user=self.user)

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn("not approved", response.data["error"].lower())

    def test_mode_switch_to_worker_rejects_rejected_profile(self):
        """Customer should not be able to switch to worker mode with REJECTED profile."""
        worker_profile = WorkerProfile.objects.create(
            user=self.user,
            status=WorkerProfile.Status.REJECTED,
            rejection_reason="Documentation incomplete",
        )
        self.user.active_mode = User.Mode.CUSTOMER
        self.user.save()

        self.client.force_authenticate(user=self.user)

        response = self.client.post(
            "/api/v1/auth/switch-mode/",
            {"mode": "worker"},
            format="json",
        )

        self.assertEqual(response.status_code, 400)
        self.assertIn("not approved", response.data["error"].lower())
        self.assertIn("rejected", response.data["error"].lower())


class CustomerSavedVehicleApiTest(APITestCase):
    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543211", name="Vehicle User")
        self.client = APIClient()
        self.client.force_authenticate(user=self.user)
        self.make = VehicleMake.objects.create(vehicle_type="car", name="AIRway Test Hyundai")
        self.model = VehicleModel.objects.create(
            make=self.make, name="AIRway Test i20", vehicle_class="AIRway Hatchback"
        )

    def test_customer_can_save_vehicle_as_default(self):
        response = self.client.post("/api/v1/auth/vehicles/", {
            "vehicle_type": "car",
            "vehicle_model": self.model.id,
            "is_default": True,
        }, format="json")
        self.assertEqual(response.status_code, status.HTTP_201_CREATED, response.data)
        self.assertTrue(response.data["is_default"])
        self.assertEqual(response.data["vehicle_model_detail"]["name"], "AIRway Test i20")

    def test_only_one_default_vehicle_is_kept_per_customer(self):
        first = CustomerVehicle.objects.create(
            user=self.user, vehicle_type="car", vehicle_model=self.model, is_default=True
        )
        second = CustomerVehicle.objects.create(
            user=self.user, vehicle_type="bike", is_default=False
        )
        response = self.client.post(
            f"/api/v1/auth/vehicles/{second.id}/set-default/", {}, format="json"
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        first.refresh_from_db()
        second.refresh_from_db()
        self.assertFalse(first.is_default)
        self.assertTrue(second.is_default)

    def test_vehicle_model_must_match_vehicle_type(self):
        response = self.client.post("/api/v1/auth/vehicles/", {
            "vehicle_type": "bike",
            "vehicle_model": self.model.id,
        }, format="json")
        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)

    def test_customer_can_save_vehicle_class_without_exact_model(self):
        response = self.client.post("/api/v1/auth/vehicles/", {
            "vehicle_type": "car",
            "vehicle_class": "SUV",
            "custom_make": "Other",
            "is_default": True,
        }, format="json")
        self.assertEqual(response.status_code, status.HTTP_201_CREATED, response.data)
        self.assertEqual(response.data["vehicle_class"], "SUV")
        self.assertEqual(response.data["custom_make"], "Other")



class FirebaseGoogleAccountTests(APITestCase):
    @patch("apps.accounts.views.verify_firebase_token")
    def test_google_only_user_is_created_and_reused_by_firebase_uid(self, verify_token):
        from apps.accounts.models import ConsentLog

        verify_token.return_value = {
            "uid": "firebase-google-uid-001",
            "firebase": {"sign_in_provider": "google.com"},
            "email": "google.user@example.com",
            "email_verified": True,
            "name": "Google User",
        }
        first = self.client.post(
            "/api/v1/auth/firebase-login/",
            {
                "id_token": "verified-google-token",
                "terms_accepted": True,
                "privacy_accepted": True,
            },
            format="json",
        )
        self.assertEqual(first.status_code, status.HTTP_200_OK, first.data)
        self.assertIsNone(first.data["user"]["phone"])
        self.assertEqual(User.objects.filter(firebase_uid="firebase-google-uid-001").count(), 1)
        self.assertEqual(
            ConsentLog.objects.filter(
                user__firebase_uid="firebase-google-uid-001",
                version="draft-1",
            ).count(),
            2,
        )

        second = self.client.post(
            "/api/v1/auth/firebase-login/",
            {"id_token": "same-google-account"},
            format="json",
        )
        self.assertEqual(second.status_code, status.HTTP_200_OK, second.data)
        self.assertEqual(User.objects.filter(firebase_uid="firebase-google-uid-001").count(), 1)

    @patch("apps.accounts.views.verify_firebase_token")
    def test_google_signin_does_not_auto_link_by_matching_email(self, verify_token):
        phone_user = User.objects.create_user(
            phone="+919876543219",
            email="same@example.com",
        )
        verify_token.return_value = {
            "uid": "firebase-google-uid-002",
            "firebase": {"sign_in_provider": "google.com"},
            "email": "same@example.com",
            "email_verified": True,
            "name": "Same Email",
        }
        response = self.client.post(
            "/api/v1/auth/firebase-login/",
            {
                "id_token": "google-token",
                "terms_accepted": True,
                "privacy_accepted": True,
            },
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        google_user = User.objects.get(firebase_uid="firebase-google-uid-002")
        self.assertNotEqual(google_user.pk, phone_user.pk)
        self.assertEqual(User.objects.filter(email="same@example.com").count(), 2)


    @patch("apps.accounts.views.verify_firebase_token")
    def test_new_google_account_requires_policy_consent(self, verify_token):
        verify_token.return_value = {
            "uid": "firebase-google-uid-consent",
            "firebase": {"sign_in_provider": "google.com"},
            "email": "consent@example.com",
            "email_verified": True,
            "name": "Consent User",
        }
        response = self.client.post(
            "/api/v1/auth/firebase-login/",
            {"id_token": "google-token"},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
        self.assertFalse(User.objects.filter(firebase_uid="firebase-google-uid-consent").exists())

    @patch("apps.accounts.views.verify_firebase_token")
    def test_google_signup_applies_referral_code_at_account_creation(self, verify_token):
        from apps.accounts.models import Referral

        referrer = User.objects.create_user(
            phone="+919876543217",
            name="Referral Owner",
        )
        verify_token.return_value = {
            "uid": "firebase-google-uid-referred",
            "firebase": {"sign_in_provider": "google.com"},
            "email": "referred-google@example.com",
            "email_verified": True,
            "name": "Referred Google User",
        }
        response = self.client.post(
            "/api/v1/auth/firebase-login/",
            {
                "id_token": "google-token",
                "terms_accepted": True,
                "privacy_accepted": True,
                "referral_code": referrer.referral_code,
            },
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK, response.data)
        referred = User.objects.get(firebase_uid="firebase-google-uid-referred")
        self.assertTrue(Referral.objects.filter(referrer=referrer, referred=referred).exists())

class AccountLanguageAndConsentTests(APITestCase):
    def setUp(self):
        self.user = User.objects.create_user(phone="+919876543218")
        self.client.force_authenticate(user=self.user)

    def test_language_preference_is_saved_and_returned(self):
        response = self.client.patch(
            "/api/v1/auth/language/",
            {"language": "en"},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.user.refresh_from_db()
        self.assertEqual(self.user.language, "en")
        self.assertEqual(self.client.get("/api/v1/auth/me/").data["language"], "en")

    def test_invalid_language_is_rejected(self):
        response = self.client.patch(
            "/api/v1/auth/language/",
            {"language": "fr"},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)

    def test_legal_consent_records_both_documents_and_version(self):
        response = self.client.post(
            "/api/v1/auth/legal-consent/",
            {"terms_accepted": True, "privacy_accepted": True},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_200_OK)
        self.assertTrue(response.data["consent_complete"])
        self.assertTrue(response.data["is_draft"])
        self.assertEqual(
            self.user.consents.filter(version="draft-1").count(),
            2,
        )

    def test_legal_consent_requires_both_documents(self):
        response = self.client.post(
            "/api/v1/auth/legal-consent/",
            {"terms_accepted": True, "privacy_accepted": False},
            format="json",
        )
        self.assertEqual(response.status_code, status.HTTP_400_BAD_REQUEST)
