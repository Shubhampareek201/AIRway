from decimal import Decimal

from django.core.exceptions import ValidationError
from django.test import TestCase

from .models import FinanceAccount, FinanceJournal, FinanceJournalEntry
from .services import IdempotencyConflict, InvalidJournal, post_journal


class FinanceLedgerTests(TestCase):
    def setUp(self):
        FinanceAccount.objects.create(
            code="9991", name="Ledger test bank", account_type="asset", normal_balance="debit"
        )
        FinanceAccount.objects.create(
            code="9992", name="Ledger test payable", account_type="liability", normal_balance="credit"
        )

    def lines(self, amount="125.50"):
        return [
            {"account_code": "9991", "debit": amount, "credit": "0"},
            {"account_code": "9992", "debit": "0", "credit": amount},
        ]

    def test_posts_balanced_journal(self):
        journal = post_journal(
            idempotency_key="test:balanced:1",
            source_type="test",
            source_id="1",
            description="Balanced test",
            lines=self.lines(),
        )
        self.assertEqual(journal.status, FinanceJournal.Status.POSTED)
        self.assertIsNotNone(journal.posted_at)
        entries = list(journal.entries.order_by("line_number"))
        self.assertEqual(len(entries), 2)
        self.assertEqual(sum((row.debit for row in entries), Decimal("0.00")), Decimal("125.50"))
        self.assertEqual(sum((row.credit for row in entries), Decimal("0.00")), Decimal("125.50"))

    def test_same_idempotency_key_and_payload_returns_original(self):
        kwargs = dict(
            idempotency_key="test:replay:1",
            source_type="test",
            source_id="1",
            description="Replay test",
            lines=self.lines(),
        )
        first = post_journal(**kwargs)
        second = post_journal(**kwargs)
        self.assertEqual(first.pk, second.pk)
        self.assertEqual(FinanceJournal.objects.filter(idempotency_key="test:replay:1").count(), 1)

    def test_same_idempotency_key_with_different_payload_is_rejected(self):
        kwargs = dict(
            idempotency_key="test:conflict:1",
            source_type="test",
            source_id="1",
            description="Conflict test",
            lines=self.lines(),
        )
        post_journal(**kwargs)
        kwargs["lines"] = self.lines("126.00")
        with self.assertRaises(IdempotencyConflict):
            post_journal(**kwargs)

    def test_unbalanced_journal_is_rejected_without_writing(self):
        with self.assertRaises(InvalidJournal):
            post_journal(
                idempotency_key="test:unbalanced:1",
                source_type="test",
                description="Unbalanced",
                lines=[
                    {"account_code": "9991", "debit": "100", "credit": "0"},
                    {"account_code": "9992", "debit": "0", "credit": "99"},
                ],
            )
        self.assertFalse(FinanceJournal.objects.filter(idempotency_key="test:unbalanced:1").exists())

    def test_unknown_account_is_rejected(self):
        with self.assertRaises(InvalidJournal):
            post_journal(
                idempotency_key="test:missing:1",
                source_type="test",
                description="Missing account",
                lines=[
                    {"account_code": "9991", "debit": "10", "credit": "0"},
                    {"account_code": "0000", "debit": "0", "credit": "10"},
                ],
            )

    def test_posted_journal_rejects_new_entries(self):
        journal = post_journal(
            idempotency_key="test:no-append:1",
            source_type="test",
            description="No append test",
            lines=self.lines("10"),
        )
        with self.assertRaises(ValidationError):
            FinanceJournalEntry.objects.create(
                journal=journal,
                account=FinanceAccount.objects.get(code="9991"),
                line_number=3,
                debit="1.00",
                credit="0.00",
            )
        with self.assertRaises(ValidationError):
            FinanceJournalEntry.objects.bulk_create([
                FinanceJournalEntry(
                    journal=journal,
                    account=FinanceAccount.objects.get(code="9991"),
                    line_number=3,
                    debit="1.00",
                    credit="0.00",
                )
            ])

    def test_posted_entries_cannot_be_edited_or_deleted(self):
        journal = post_journal(
            idempotency_key="test:immutable:1",
            source_type="test",
            description="Immutable test",
            lines=self.lines("10"),
        )
        entry = journal.entries.first()
        entry.memo = "tampered"
        with self.assertRaises(ValidationError):
            entry.save()
        with self.assertRaises(ValidationError):
            journal.entries.filter(pk=entry.pk).update(memo="tampered")
        with self.assertRaises(ValidationError):
            journal.delete()
        with self.assertRaises(ValidationError):
            entry.delete()
