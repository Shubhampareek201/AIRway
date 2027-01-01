"""Regression coverage for the shared admin and worker review workspace."""
from django.contrib.auth.models import Permission
from django.test import TestCase
from django.urls import reverse

from apps.accounts.models import User
from apps.workers.models import WorkerProfile


class AdminWorkspaceTests(TestCase):
    @classmethod
    def setUpTestData(cls):
        cls.owner = User.objects.create_superuser(phone="+919876543101", password="demo-owner")
        cls.staff = User.objects.create_user(phone="+919876543102", is_staff=True)
        cls.staff.user_permissions.add(Permission.objects.get(
            content_type__app_label="accounts", codename="view_supportticket",
        ))
        cls.worker = WorkerProfile.objects.create(
            user=User.objects.create_user(phone="+919876543103", name="Sample worker"),
        )

    def test_both_sign_in_pages_keep_their_own_auth_fields(self):
        for name, field in (("admin:login", "username"), ("admin_dashboard:login", "phone")):
            with self.subTest(name=name):
                page = self.client.get(reverse(name))
                self.assertContains(page, 'class="aw-login"')
                self.assertContains(page, f'name="{field}"')
                self.assertContains(page, 'name="csrfmiddlewaretoken"')
                self.assertContains(page, 'name="password"')

    def test_navigation_is_shared_across_review_lists_and_editors(self):
        self.client.force_login(self.owner)
        for path in (
            reverse("admin:index"), reverse("admin_dashboard:dashboard"),
            reverse("admin:app_list", args=["catalog"]),
            reverse("admin:catalog_service_changelist"),
            reverse("admin:workers_workerprofile_change", args=[self.worker.pk]),
        ):
            with self.subTest(path=path):
                page = self.client.get(path)
                self.assertContains(page, 'class="aw-rail"')
                self.assertContains(page, reverse("admin_dashboard:applications"))
                self.assertContains(page, reverse("admin:bookings_booking_changelist"))
                self.assertContains(page, "core/console/workspace.css")

    def test_dashboard_queues_link_to_filtered_lists(self):
        self.client.force_login(self.owner)
        page = self.client.get(reverse("admin:index"))
        self.assertContains(page, reverse("admin_dashboard:applications") + "?status=pending")
        self.assertContains(page, reverse("admin:accounts_supportticket_changelist") + "?status__exact=open")
        self.assertContains(page, reverse("admin:bookings_bookingfollowup_changelist") + "?state__exact=review")

    def test_staff_only_see_authorised_tools(self):
        self.client.force_login(self.staff)
        page = self.client.get(reverse("admin:index"))
        self.assertContains(page, reverse("admin:accounts_supportticket_changelist"))
        self.assertNotContains(page, reverse("admin_dashboard:applications"))
        self.assertNotContains(page, reverse("admin:workers_workerprofile_changelist"))
        self.assertNotContains(page, reverse("admin:bookings_bookingdispute_changelist"))
        self.assertEqual(self.client.get(reverse("admin_dashboard:applications")).status_code, 302)

    def test_application_keeps_search_context_and_uses_real_profile_url(self):
        self.client.force_login(self.owner)
        query = "?status=pending&q=Sample&page=1"
        applications = reverse("admin_dashboard:applications")
        detail = reverse("admin_dashboard:application_detail", args=[self.worker.pk])
        listing = self.client.get(applications + query)
        self.assertContains(listing, detail + query.replace("&", "&amp;"))
        page = self.client.get(detail + query)
        self.assertContains(page, applications + query.replace("&", "&amp;"))
        self.assertContains(page, reverse("admin:workers_workerprofile_change", args=[self.worker.pk]))
        self.assertFalse(page.context["can_approve"])
        self.assertEqual(page.context["completed_checks"], 0)
        self.assertEqual(len(page.context["checklist"]), 5)

    def test_bulk_rejection_preview_preserves_selection_without_mutating(self):
        self.client.force_login(self.owner)
        response = self.client.post(reverse("admin:workers_workerprofile_changelist"), {
            "action": "reject_workers", "_selected_action": self.worker.pk, "index": 0,
        })
        self.assertContains(response, f'name="_selected_action" value="{self.worker.pk}"')
        self.worker.refresh_from_db()
        self.assertEqual(self.worker.status, "pending")

    def test_financial_queues_and_records_follow_assigned_permissions(self):
        self.client.force_login(self.staff)
        home = reverse("admin:index")
        for model in ("payment", "paymentrefund", "refundfinancereview"):
            url = reverse(f"admin:payments_{model}_changelist")
            self.assertEqual(self.client.get(url).status_code, 403)
            self.assertNotContains(self.client.get(home), url)
            self.staff.user_permissions.add(Permission.objects.get(
                content_type__app_label="payments", codename=f"view_{model}",
            ))
            self.assertEqual(self.client.get(url).status_code, 200)
        self.assertContains(self.client.get(home), "?gateway_check=review")
        self.assertContains(self.client.get(home), "?gateway_check=waiting")
        self.assertEqual(self.client.get(reverse("admin:payments_paymentrefund_add")).status_code, 403)
