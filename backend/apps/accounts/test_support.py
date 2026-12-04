from uuid import uuid4

from django.contrib.auth import get_user_model
from rest_framework.test import APITestCase


class SupportTicketTests(APITestCase):
    def test_retry_reply_and_private_history(self):
        user = get_user_model().objects.create_user(phone="9876000001")
        other = get_user_model().objects.create_user(phone="9876000002")
        url = "/api/v1/auth/support/"
        self.assertIn(self.client.get(url).status_code, (401, 403))
        self.client.force_authenticate(user)
        body = {"request_id": str(uuid4()), "message": "Please check my payment"}
        created = self.client.post(url, body, format="json")
        self.assertEqual(created.status_code, 201)
        retry = self.client.post(url, body, format="json")
        self.assertEqual(retry.status_code, 200)
        self.assertEqual(created.data["id"], retry.data["id"])
        self.assertEqual(self.client.post(url, {**body, "message": "Changed"}, format="json").status_code, 409)
        self.assertEqual(len(self.client.get(url).data), 1)
        self.client.force_authenticate(other)
        self.assertEqual(self.client.get(url).data, [])
