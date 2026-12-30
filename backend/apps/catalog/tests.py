from django.test import TestCase

from rest_framework.test import APIClient

from apps.catalog.models import Category, Service, ServiceVariant, VehicleMake, VehicleModel


class CatalogSerializerFieldRegressionTest(TestCase):
    """ServiceSerializer must expose category_slug alongside category and category_name."""

    def setUp(self):
        self.parent = Category.objects.create(title="Cleaning", slug="cleaning")
        self.category = Category.objects.create(
            title="Home Cleaning", slug="home-cleaning", parent=self.parent
        )
        self.service = Service.objects.create(
            category=self.category,
            title="Home Cleaning",
            booking_mode="scheduled",
            pricing_type="fixed",
        )
        self.client = APIClient()

    def test_service_detail_includes_category_slug(self):
        response = self.client.get(f"/api/v1/catalog/services/{self.service.id}/?for_worker=true")

        self.assertEqual(response.status_code, 200, response.data)

        self.assertIn("category", response.data)
        self.assertIn("category_name", response.data)
        self.assertIn("category_slug", response.data)

        self.assertEqual(response.data["category"], self.category.id)
        self.assertEqual(response.data["category_name"], "Home Cleaning")
        self.assertEqual(response.data["category_slug"], "home-cleaning")

    def test_service_list_includes_category_slug(self):
        response = self.client.get("/api/v1/catalog/services/?for_worker=true")

        self.assertEqual(response.status_code, 200, response.data)

        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(len(results), 1)

        service = results[0]
        self.assertEqual(service["category_slug"], "home-cleaning")
        self.assertEqual(service["category_name"], "Home Cleaning")


class CatalogServiceListFilterTest(TestCase):
    """Service list API filters: active-only, popular, category."""

    def setUp(self):
        self.client = APIClient()
        self.cleaning = Category.objects.create(title="Cleaning", slug="cleaning")
        self.beauty = Category.objects.create(title="Beauty", slug="beauty")

        self.active_home_cleaning = Service.objects.create(
            category=self.cleaning,
            title="Active Home Cleaning",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=True,
            is_popular=True,
        )
        self.draft_beauty = Service.objects.create(
            category=self.beauty,
            title="Inactive Beauty Service",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=False,
            is_popular=False,
        )
        self.active_beauty = Service.objects.create(
            category=self.beauty,
            title="Active Beauty Service",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=True,
            is_popular=False,
        )

    def test_list_only_active_services(self):
        """Inactive services should be excluded from list."""
        response = self.client.get("/api/v1/catalog/services/?for_worker=true")
        self.assertEqual(response.status_code, 200)

        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(len(results), 2)
        titles = [r["title"] for r in results]
        self.assertIn("Active Home Cleaning", titles)
        self.assertIn("Active Beauty Service", titles)
        self.assertNotIn("Inactive Beauty Service", titles)

    def test_list_with_popular_filter(self):
        """is_popular=true filter should return only popular services."""
        response = self.client.get("/api/v1/catalog/services/?for_worker=true&is_popular=true")
        self.assertEqual(response.status_code, 200)

        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0]["title"], "Active Home Cleaning")

    def test_list_with_category_filter(self):
        """category filter should return services from only that category."""
        response = self.client.get(f"/api/v1/catalog/services/?for_worker=true&category={self.beauty.id}")
        self.assertEqual(response.status_code, 200)

        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0]["title"], "Active Beauty Service")

    def test_list_combined_filters(self):
        """Multiple filters can be combined."""
        response = self.client.get(f"/api/v1/catalog/services/?for_worker=true&category={self.cleaning.id}&is_popular=true")
        self.assertEqual(response.status_code, 200)

        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0]["title"], "Active Home Cleaning")


class CatalogServiceDetailTest(TestCase):
    """Service detail view: 404 for missing/inactive service."""

    def setUp(self):
        self.client = APIClient()
        self.cleaning = Category.objects.create(title="Cleaning", slug="cleaning")
        self.active_service = Service.objects.create(
            category=self.cleaning,
            title="Active Service",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=True,
        )
        self.inactive_service = Service.objects.create(
            category=self.cleaning,
            title="Inactive Service",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=False,
        )
        self.nonexistent_id = 9999

    def test_detail_returns_200_for_active_service(self):
        """Active service should return 200 with full data."""
        response = self.client.get(f"/api/v1/catalog/services/{self.active_service.id}/?for_worker=true")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.data["title"], "Active Service")

    def test_detail_returns_404_for_inactive_service(self):
        """Inactive service should return 404 (filtered by is_active=True)."""
        response = self.client.get(f"/api/v1/catalog/services/{self.inactive_service.id}/?for_worker=true")
        self.assertEqual(response.status_code, 404)

    def test_detail_returns_404_for_nonexistent_service(self):
        """Non-existent service ID should return 404."""
        response = self.client.get(f"/api/v1/catalog/services/{self.nonexistent_id}/?for_worker=true")
        self.assertEqual(response.status_code, 404)

class WorkerEnrolledCatalogueVisibilityTest(TestCase):
    def setUp(self):
        from apps.accounts.models import User, Address
        from apps.core.models import City, Zone
        from apps.catalog.models import CityService
        from apps.workers.models import WorkerProfile, WorkerService

        self.client = APIClient()
        self.user = User.objects.create_user(
            phone="+919876543299",
            password="password123",
        )
        self.client.force_authenticate(user=self.user)

        self.city = City.objects.create(name="Jaipur", state="Rajasthan", booking_enabled=True)
        self.zone = Zone.objects.create(
            name="Vaishali Nagar",
            city=self.city,
            coverage_polygon={"type": "Polygon", "coordinates": [[
                [75.6, 26.8], [75.9, 26.8], [75.9, 27.1], [75.6, 27.1], [75.6, 26.8],
            ]]},
            is_active=True,
        )
        self.address = Address.objects.create(
            user=self.user,
            label="Home",
            house_details="House 1",
            full_address="Vaishali Nagar, Jaipur",
            zone=self.zone, latitude=26.91, longitude=75.75,
        )

        self.root = Category.objects.create(title="Home Services", slug="home-services")
        self.visible_child = Category.objects.create(
            title="Cleaning",
            slug="city-cleaning",
            parent=self.root,
        )
        self.hidden_child = Category.objects.create(
            title="Electrical",
            slug="city-electrical",
            parent=self.root,
        )
        self.visible_service = Service.objects.create(
            category=self.visible_child,
            title="Home Deep Cleaning",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=True,
        )
        self.hidden_service = Service.objects.create(
            category=self.hidden_child,
            title="Electrician Visit",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=True,
        )
        for service in (self.visible_service, self.hidden_service):
            ServiceVariant.objects.create(
                service=service,
                title="Standard",
                mrp="120.00",
                price="100.00",
                is_active=True,
            )

        worker_user = User.objects.create_user(
            phone="+919876543298",
            password="password123",
        )
        # Coverage is determined by the registered pin, even offline.
        self.worker = WorkerProfile.objects.create(
            user=worker_user, latitude=26.91, longitude=75.75,
            status=WorkerProfile.Status.PENDING,
            is_online=False,
        )
        WorkerService.objects.create(worker=self.worker, service=self.visible_service)
        WorkerService.objects.create(worker=self.worker, service=self.hidden_service)

        from apps.workers.models import WorkerSchedule
        WorkerSchedule.objects.create(worker=self.worker, weekday=0, is_active=True,
                                      start_time="09:00", end_time="18:00")
        # A city pause overrides service enrolment.
        CityService.objects.create(
            city=self.city,
            service=self.hidden_service,
            is_active=False,
        )

    def _approve(self):
        self.worker.status = self.worker.Status.APPROVED
        self.worker.save(update_fields=["status"])

    def test_pending_worker_cannot_publish_services(self):
        result = self.client.get(f"/api/v1/catalog/categories/?address_id={self.address.id}&priced_only=true")
        self.assertEqual(result.status_code, 200)
        self.assertEqual(result.data["results"], [])

    def test_categories_show_approved_offline_worker_coverage(self):
        self._approve()
        response = self.client.get(
            f"/api/v1/catalog/categories/?address_id={self.address.id}&priced_only=true"
        )

        self.assertEqual(response.status_code, 200, response.data)
        categories = response.data["results"]
        self.assertEqual([item["id"] for item in categories], [self.root.id])
        child_ids = [child["id"] for child in categories[0]["children"]]
        self.assertEqual(set(child_ids), {self.visible_child.id})

    def test_service_list_and_detail_respect_city_pause(self):
        self._approve()
        list_response = self.client.get(
            f"/api/v1/catalog/services/?address_id={self.address.id}&priced_only=true"
        )
        self.assertEqual(list_response.status_code, 200, list_response.data)
        listed_services = (
            list_response.data
            if isinstance(list_response.data, list)
            else list_response.data.get("results", [])
        )
        self.assertEqual(
            {item["id"] for item in listed_services},
            {self.visible_service.id},
        )
        self.assertTrue(all(item["is_available"] for item in listed_services))

        detail_response = self.client.get(
            f"/api/v1/catalog/services/{self.hidden_service.id}/?address_id={self.address.id}&priced_only=true"
        )
        self.assertEqual(detail_response.status_code, 404, detail_response.data)

    def test_catalogue_needs_a_selected_address(self):
        self._approve()
        response = APIClient().get("/api/v1/catalog/services/?priced_only=true")
        self.assertEqual(response.status_code, 200, response.data)
        listed_services = (
            response.data
            if isinstance(response.data, list)
            else response.data.get("results", [])
        )
        self.assertEqual(listed_services, [])


class CatalogPackageIncludedTasksTest(TestCase):
    def test_service_api_exposes_package_included_tasks(self):
        category = Category.objects.create(title="Home Cleaning", slug="home-cleaning")
        service = Service.objects.create(
            category=category,
            title="Kitchen Cleaning",
            booking_mode="scheduled",
            pricing_type="fixed",
        )
        variant = ServiceVariant.objects.create(
            service=service,
            title="Deep Kitchen Cleaning",
            description="Detailed kitchen cleaning.",
            included_tasks=[
                "Countertop and sink cleaning",
                "Grease removal",
                "Tile cleaning",
                "Cabinet interior cleaning",
            ],
            mrp="0.00",
            price="0.00",
        )

        response = APIClient().get(f"/api/v1/catalog/services/{service.id}/?for_worker=true")

        self.assertEqual(response.status_code, 200, response.data)
        self.assertEqual(response.data["variants"][0]["id"], variant.id)
        self.assertEqual(
            response.data["variants"][0]["included_tasks"],
            variant.included_tasks,
        )


class LaunchCatalogueScopeTest(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.roots = {
            slug: Category.objects.create(title=title, slug=slug)
            for slug, title in [
                ("car-wash", "Car Wash"),
                ("beauty", "Beauty"),
                ("electrical", "Electrical"),
                ("home-cleaning", "Home Cleaning"),
                ("test-qa", "Test QA"),
                ("test", "Test"),
            ]
        }
        self.child = Category.objects.create(
            title="Exterior Car Cleaning", slug="exterior-car-cleaning",
            parent=self.roots["car-wash"],
        )
        self.services = {}
        for slug, category in self.roots.items():
            self.services[slug] = Service.objects.create(
                category=category,
                title=f"{category.title} sample",
                booking_mode="scheduled",
                pricing_type="fixed",
                is_active=True,
            )
        self.child_service = Service.objects.create(
            category=self.child,
            title="Side Profile Car Wash",
            booking_mode="scheduled",
            pricing_type="fixed",
            is_active=True,
        )

    def test_launch_categories_returns_only_four_approved_roots(self):
        response = self.client.get("/api/v1/catalog/categories/?launch_only=true&for_worker=true")
        self.assertEqual(response.status_code, 200)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual(
            {item["slug"] for item in results},
            {"car-wash", "beauty", "electrical", "home-cleaning"},
        )

    def test_launch_services_excludes_test_roots_and_keeps_subcategory_services(self):
        response = self.client.get("/api/v1/catalog/services/?launch_only=true&for_worker=true")
        self.assertEqual(response.status_code, 200)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        titles = {item["title"] for item in results}
        self.assertIn("Side Profile Car Wash", titles)
        self.assertIn("Car Wash sample", titles)
        self.assertNotIn("Test sample", titles)
        self.assertNotIn("Test QA sample", titles)

    def test_launch_service_detail_rejects_service_outside_launch_roots(self):
        response = self.client.get(
            f"/api/v1/catalog/services/{self.services['test'].id}/?launch_only=true"
        )
        self.assertEqual(response.status_code, 404)



class BeautyAudienceValidationTest(TestCase):
    def setUp(self):
        self.root = Category.objects.create(title="Beauty", slug="beauty")
        self.hair = Category.objects.create(
            title="Hair Services", slug="hair-services", parent=self.root
        )
        self.mens_service = Service.objects.create(
            category=self.hair, title="Men's Haircut", audience="men"
        )
        self.womens_service = Service.objects.create(
            category=self.hair, title="Women's Haircut", audience="women"
        )
        self.unisex_service = Service.objects.create(
            category=self.hair, title="Head Massage", audience="all"
        )

    def test_men_selection_accepts_men_and_unisex_services(self):
        from apps.catalog.audience import validate_beauty_audience

        validate_beauty_audience(self.mens_service, {"beauty_audience": "men"})
        validate_beauty_audience(self.unisex_service, {"beauty_audience": "men"})

    def test_women_selection_rejects_mens_only_service(self):
        from apps.catalog.audience import validate_beauty_audience

        with self.assertRaisesMessage(ValueError, "not listed for the selected Beauty audience"):
            validate_beauty_audience(self.mens_service, {"beauty_audience": "women"})

    def test_both_selection_accepts_only_unisex_services(self):
        from apps.catalog.audience import validate_beauty_audience

        validate_beauty_audience(self.unisex_service, {"beauty_audience": "both"})
        with self.assertRaises(ValueError):
            validate_beauty_audience(self.womens_service, {"beauty_audience": "both"})

    def test_invalid_beauty_audience_is_rejected(self):
        from apps.catalog.audience import validate_beauty_audience

        with self.assertRaisesMessage(ValueError, "Choose Men, Women or Both"):
            validate_beauty_audience(self.unisex_service, {"beauty_audience": "children"})



class CategoryAudienceOptionsApiTest(TestCase):
    def test_category_tree_exposes_admin_managed_audience_options(self):
        from apps.catalog.models import CategoryAudienceOption

        beauty = Category.objects.create(title="Beauty", slug="beauty")
        CategoryAudienceOption.objects.create(
            category=beauty,
            audience="men",
            title="Men",
            subtitle="Haircut and grooming",
            image="",
            sort_order=1,
            is_active=True,
        )
        CategoryAudienceOption.objects.create(
            category=beauty,
            audience="women",
            title="Women",
            subtitle="Hair, skin and makeup",
            image="",
            sort_order=2,
            is_active=False,
        )

        response = APIClient().get("/api/v1/catalog/categories/?launch_only=true&for_worker=true")

        self.assertEqual(response.status_code, 200, response.data)
        result = next(item for item in response.data["results"] if item["slug"] == "beauty")
        self.assertEqual(
            [item["audience"] for item in result["audience_options"]],
            ["men"],
        )
        self.assertEqual(result["audience_options"][0]["title"], "Men")

class BeautyCatalogueStagingCommandTest(TestCase):
    def test_beauty_catalogue_command_stages_new_records_inactive_and_idempotently(self):
        from django.core.management import call_command

        root = Category.objects.create(title="Beauty", slug="beauty")
        Category.objects.create(
            title="Grooming & Massage",
            slug="grooming-massage",
            parent=root,
        )

        call_command("configure_beauty_catalogue", verbosity=0)

        service = Service.objects.get(
            category__parent=root,
            title="Men's Face Cleanup",
        )
        self.assertFalse(service.is_active)
        self.assertEqual(service.audience, Service.Audience.MEN)
        self.assertTrue(service.variants.exists())
        self.assertTrue(service.form_fields.exists())

        variant = service.variants.first()
        self.assertFalse(variant.is_active)
        self.assertEqual(variant.price, 0)

        # Admin changes must survive a rerun of the staging command.
        service.description = "Admin-approved description draft"
        service.save(update_fields=["description", "updated_at"])
        call_command("configure_beauty_catalogue", verbosity=0)
        service.refresh_from_db()
        self.assertEqual(service.description, "Admin-approved description draft")
        self.assertEqual(
            Service.objects.filter(category__parent=root, title="Men's Face Cleanup").count(),
            1,
        )



class ConfigureLaunchCatalogueDemoPricingTest(TestCase):
    def test_every_active_launch_service_gets_a_demo_price(self):
        from django.core.management import call_command
        from apps.catalog.pricing import service_pricing_ready

        beauty = Category.objects.create(title="Beauty", slug="beauty")
        car = Category.objects.create(title="Car Wash", slug="car-wash")
        electrical = Category.objects.create(title="Electrical", slug="electrical")
        home = Category.objects.create(title="Home Cleaning", slug="home-cleaning")

        fixed = Service.objects.create(
            category=beauty,
            title="New Test Beauty Service",
            pricing_type=Service.PricingType.FIXED,
        )
        ServiceVariant.objects.create(
            service=fixed, title="Standard", mrp="0.00", price="0.00"
        )
        per_unit = Service.objects.create(
            category=home,
            title="Sofa Cleaning",
            pricing_type=Service.PricingType.PER_UNIT,
            unit_label="seat",
        )
        quote = Service.objects.create(
            category=electrical,
            title="Electrical Inspection",
            pricing_type=Service.PricingType.QUOTE,
            booking_mode=Service.BookingMode.SCHEDULED,
        )
        full_home = Service.objects.create(
            category=home,
            title="Full Home Cleaning",
            pricing_type=Service.PricingType.FIXED,
        )
        ServiceVariant.objects.create(
            service=full_home,
            title="Deep Cleaning — 1 BHK",
            mrp="0.00",
            price="0.00",
        )
        car_service = Service.objects.create(
            category=car,
            title="New Test Car Service",
            pricing_type=Service.PricingType.FIXED,
        )

        call_command("configure_launch_catalogue", apply=True, verbosity=0)

        for service in (fixed, per_unit, quote, full_home, car_service):
            service.refresh_from_db()
            self.assertTrue(
                service_pricing_ready(service),
                f"{service.title} did not receive a usable demo price",
            )
        self.assertEqual(quote.booking_mode, Service.BookingMode.INSPECTION)
        self.assertGreater(quote.visit_fee, 0)
        self.assertEqual(
            full_home.variants.get(title="Deep Cleaning — 1 BHK").price,
            2499,
        )


class CarWashVehicleCatalogueApiTest(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.car_make = VehicleMake.objects.create(vehicle_type="car", name="AIRway Test Car Make")
        self.bike_make = VehicleMake.objects.create(vehicle_type="bike", name="AIRway Test Bike Make")
        self.car_model = VehicleModel.objects.create(
            make=self.car_make, name="AIRway Test Car", vehicle_class="AIRway Hatchback"
        )
        VehicleModel.objects.create(make=self.bike_make, name="AIRway Test Bike")

    def test_vehicle_makes_are_filtered_by_type(self):
        response = self.client.get("/api/v1/catalog/vehicle-makes/?vehicle_type=car&search=AIRway%20Test%20Car%20Make")
        self.assertEqual(response.status_code, 200)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual([item["name"] for item in results], ["AIRway Test Car Make"])

    def test_vehicle_models_are_filtered_by_make_and_type(self):
        response = self.client.get(
            f"/api/v1/catalog/vehicle-models/?make={self.car_make.id}&vehicle_type=car"
        )
        self.assertEqual(response.status_code, 200)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        self.assertEqual([item["name"] for item in results], ["AIRway Test Car"])
        self.assertEqual(results[0]["vehicle_class"], "AIRway Hatchback")


class CarWashVehicleBranchFilterTest(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.root = Category.objects.create(title="Car Wash", slug="car-wash")
        self.car = Category.objects.create(title="Car", slug="car", parent=self.root)
        self.bike = Category.objects.create(title="Bike", slug="bike", parent=self.root)
        self.exterior_car = Category.objects.create(
            title="Exterior Car Cleaning", slug="exterior-car-cleaning", parent=self.car
        )
        self.exterior_bike = Category.objects.create(
            title="Exterior Bike Cleaning", slug="exterior-bike-cleaning", parent=self.bike
        )
        self.car_service = Service.objects.create(
            category=self.exterior_car, title="Car Exterior Wash",
            booking_mode="scheduled", pricing_type="fixed",
        )
        self.bike_service = Service.objects.create(
            category=self.exterior_bike, title="Bike Exterior Wash",
            booking_mode="scheduled", pricing_type="fixed",
        )

    def test_car_selection_hides_bike_services(self):
        response = self.client.get(
            "/api/v1/catalog/services/?for_worker=true&category_answers=%7B%22vehicle_kind%22%3A%22Car%22%7D"
        )
        self.assertEqual(response.status_code, 200, response.data)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        ids = {item["id"] for item in results}
        self.assertIn(self.car_service.id, ids)
        self.assertNotIn(self.bike_service.id, ids)

    def test_bike_selection_hides_car_services(self):
        response = self.client.get(
            "/api/v1/catalog/services/?for_worker=true&category_answers=%7B%22vehicle_kind%22%3A%22Bike%22%7D"
        )
        self.assertEqual(response.status_code, 200, response.data)
        results = response.data if isinstance(response.data, list) else response.data.get("results", [])
        ids = {item["id"] for item in results}
        self.assertIn(self.bike_service.id, ids)
        self.assertNotIn(self.car_service.id, ids)


class VehicleCatalogueClassFilterTest(TestCase):
    def setUp(self):
        self.client = APIClient()
        self.maruti = VehicleMake.objects.create(vehicle_type="car", name="AIRway Test Maruti")
        self.hyundai = VehicleMake.objects.create(vehicle_type="car", name="AIRway Test Hyundai")
        self.honda_bike = VehicleMake.objects.create(vehicle_type="bike", name="AIRway Test Honda Bike")
        VehicleModel.objects.create(make=self.maruti, name="AIRway Test Swift", vehicle_class="AIRway Hatchback")
        VehicleModel.objects.create(make=self.maruti, name="AIRway Test Brezza", vehicle_class="AIRway SUV")
        VehicleModel.objects.create(make=self.hyundai, name="AIRway Test i20", vehicle_class="AIRway Hatchback")
        VehicleModel.objects.create(make=self.honda_bike, name="AIRway Test Activa", vehicle_class="AIRway Scooter")

    def test_manufacturers_are_filtered_by_selected_vehicle_class(self):
        response = self.client.get(
            "/api/v1/catalog/vehicle-makes/?vehicle_type=car&vehicle_class=AIRway%20Hatchback&search=AIRway%20Test"
        )
        self.assertEqual(response.status_code, 200, response.data)
        results = response.data if isinstance(response.data, list) else response.data["results"]
        self.assertEqual({item["id"] for item in results}, {self.maruti.id, self.hyundai.id})

    def test_models_are_filtered_by_class_and_search(self):
        response = self.client.get(
            f"/api/v1/catalog/vehicle-models/?make={self.maruti.id}&vehicle_type=car&vehicle_class=AIRway%20Hatchback&search=AIRway%20Test%20Swift"
        )
        self.assertEqual(response.status_code, 200, response.data)
        results = response.data if isinstance(response.data, list) else response.data["results"]
        self.assertEqual([item["name"] for item in results], ["AIRway Test Swift"])

    def test_vehicle_class_filter_does_not_mix_car_and_bike_manufacturers(self):
        response = self.client.get(
            "/api/v1/catalog/vehicle-makes/?vehicle_type=car&vehicle_class=AIRway%20Hatchback&search=AIRway%20Test"
        )
        results = response.data if isinstance(response.data, list) else response.data["results"]
        self.assertNotIn(self.honda_bike.id, {item["id"] for item in results})

class ElectricalCategoryAnswerFilterTest(TestCase):
    def setUp(self):
        self.root = Category.objects.create(
            title="Electrical",
            slug="electrical",
            flow_steps=[{
                "key": "work_type",
                "title": "What do you need?",
                "type": "select",
                "options": ["Repair", "Installation"],
                "filter_children": True,
                "child_slugs": {
                    "Repair": ["electrical-repair"],
                    "Installation": ["electrical-installation"],
                },
            }],
        )
        self.repair = Category.objects.create(
            title="Repair", slug="electrical-repair", parent=self.root
        )
        self.installation = Category.objects.create(
            title="Installation", slug="electrical-installation", parent=self.root
        )
        self.repair_service = Service.objects.create(
            category=self.repair, title="Fan Repair",
            booking_mode="inspection", pricing_type="quote",
        )
        self.installation_service = Service.objects.create(
            category=self.installation, title="Fan Installation",
            booking_mode="scheduled", pricing_type="fixed",
        )
        self.other_service = Service.objects.create(
            category=Category.objects.create(title="Plumbing", slug="plumbing"),
            title="Tap Repair", booking_mode="scheduled", pricing_type="fixed",
        )

    def test_category_flow_mapping_limits_electrical_services_to_selected_branch(self):
        from apps.catalog.views import _category_answer_service_ids

        visible = _category_answer_service_ids({"work_type": "Repair"})
        self.assertIn(self.repair_service.id, visible)
        self.assertNotIn(self.installation_service.id, visible)
        self.assertIn(self.other_service.id, visible)

    def test_unknown_work_type_does_not_hide_all_electrical_services(self):
        from apps.catalog.views import _category_answer_service_ids

        visible = _category_answer_service_ids({"work_type": "Emergency"})
        self.assertIn(self.repair_service.id, visible)
        self.assertIn(self.installation_service.id, visible)
