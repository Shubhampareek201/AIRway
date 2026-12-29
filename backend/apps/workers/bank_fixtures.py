"""Test fixtures for withdrawals that already have a confirmed destination."""
from .models import WorkerPayoutBank


def confirmed_bank(worker):
    bank = WorkerPayoutBank.objects.create(
        worker=worker, provider="demo", reference="demo-01",
        bank_name="AIRway Demo Bank", holder_name="Aarav Sharma",
        ifsc="DEMO0000001", last4="2411",
    )
    return str(bank.version)
