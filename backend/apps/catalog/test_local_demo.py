from django.test import TestCase

from apps.accounts.models import User
from apps.catalog.management.commands.seed_local_demo import Command
from apps.core.coverage import resolve_active_zone
from apps.wallet.models import Wallet
from apps.workers.eligibility import eligible_worker_profiles


class LocalDemoTests(TestCase):
    def test_second_seed_preserves_credit_and_eligible_workers(self):
        seed = Command().seed
        seed("demo-testing-password")
        seed("different-test-password")
        customer = User.objects.get(phone="+919000001001")
        self.assertTrue(customer.check_password("demo-testing-password"))
        wallet = Wallet.objects.get(user=customer)
        self.assertEqual(wallet.balance, 10000)
        self.assertEqual(wallet.transactions.count(), 1)
        address = customer.addresses.get()
        zone = resolve_active_zone(latitude=address.latitude, longitude=address.longitude)
        self.assertEqual(zone, address.zone)
        self.assertEqual(eligible_worker_profiles(zone=zone).distinct().count(), 2)
