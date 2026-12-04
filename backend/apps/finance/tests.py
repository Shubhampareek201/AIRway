from decimal import Decimal
from types import SimpleNamespace

from django.core.exceptions import ValidationError
from django.test import SimpleTestCase, TestCase
from django.utils import timezone

from .admin import WorkerRecoveryCaseAdminForm

from .models import FinanceAccount, FinanceJournal, FinanceJournalEntry
from .services import (
    IdempotencyConflict, InvalidJournal, calculate_cod_cash_allocation,
    post_journal, record_payment_capture, record_payment_refund_component,
)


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


    def test_zero_value_legacy_capture_does_not_create_empty_journal(self):
        payment = SimpleNamespace(
            pk=9001, amount=Decimal("0.00"), wallet_amount=Decimal("0.00"),
            order_id=None, booking_id=77, stage="legacy", method="razorpay",
            paid_at=None, gateway_fee_recorded_at=None,
            gateway_fee_amount=None, gateway_fee_tax_amount=None,
        )

        self.assertIsNone(record_payment_capture(payment, source="webhook"))
        self.assertFalse(FinanceJournal.objects.filter(source_id="9001").exists())

    def test_wallet_only_capture_posts_customer_funds_liability(self):
        payment = SimpleNamespace(
            pk=9002, amount=Decimal("0.00"), wallet_amount=Decimal("125.00"),
            order_id=88, booking_id=None, stage="advance", method="wallet",
            paid_at=None, gateway_fee_recorded_at=None,
            gateway_fee_amount=None, gateway_fee_tax_amount=None,
        )

        journal = record_payment_capture(payment, source="test")
        entries = list(journal.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            [(entry.account.code, entry.debit, entry.credit) for entry in entries],
            [("2020", Decimal("125.00"), Decimal("0.00")),
             ("2030", Decimal("0.00"), Decimal("125.00"))],
        )



    def test_worker_earning_payable_and_payout_are_journalled_once(self):
        from .services import record_worker_earning_payable, record_worker_earning_payout

        payment = SimpleNamespace(
            method="razorpay", pk=9010, amount=Decimal("100.00"),
            wallet_amount=Decimal("0.00"), order_id=90, booking_id=None,
            stage="balance", paid_at=None, gateway_fee_recorded_at=None,
            gateway_fee_amount=None, gateway_fee_tax_amount=None,
        )
        record_payment_capture(payment, source="test")
        earning = SimpleNamespace(
            pk=9011, booking_id=91, worker_id=92, payment_id=9010,
            payment=payment, gross_amount=Decimal("100.00"),
            net_amount=Decimal("120.00"), available_at=None,
            updated_at=None, paid_at=None,
        )
        accrual = record_worker_earning_payable(earning)
        entries = list(accrual.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            [(row.account.code, row.debit, row.credit) for row in entries],
            [("2030", Decimal("100.00"), Decimal("0.00")),
             ("5030", Decimal("20.00"), Decimal("0.00")),
             ("2000", Decimal("0.00"), Decimal("120.00"))],
        )
        self.assertEqual(record_worker_earning_payable(earning).pk, accrual.pk)

        earning.paid_at = None
        payout = record_worker_earning_payout(
            earning, payout_reference="UTR-FINANCE-9011"
        )
        payout_entries = list(payout.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            [(row.account.code, row.debit, row.credit) for row in payout_entries],
            [("2000", Decimal("120.00"), Decimal("0.00")),
             ("1000", Decimal("0.00"), Decimal("120.00"))],
        )
        self.assertEqual(
            record_worker_earning_payout(
                earning, payout_reference="UTR-FINANCE-9011"
            ).pk,
            payout.pk,
        )

    def test_cod_worker_earning_is_not_mistaken_for_airway_held_cash(self):
        from .services import record_worker_earning_payable, record_worker_earning_payout

        earning = SimpleNamespace(
            pk=9012, booking_id=93, worker_id=94, payment_id=9012,
            payment=SimpleNamespace(pk=9012, method="cod"), gross_amount=Decimal("200.00"),
            net_amount=Decimal("150.00"), available_at=None, updated_at=None,
            paid_at=None,
        )
        self.assertIsNone(record_worker_earning_payable(earning))
        self.assertIsNone(record_worker_earning_payout(
            earning, payout_reference="UTR-COD-9012"
        ))



    def test_cod_cash_allocation_when_worker_payout_exceeds_collected_cash(self):
        split = calculate_cod_cash_allocation(
            cash_collected="70.00", worker_payout="150.00",
        )
        self.assertEqual(split, {
            "cash_collected": Decimal("70.00"),
            "worker_cash_retained": Decimal("70.00"),
            "airway_remittance_due": Decimal("0.00"),
            "additional_worker_payout_due": Decimal("80.00"),
        })

    def test_cod_cash_allocation_when_collected_cash_exceeds_worker_payout(self):
        split = calculate_cod_cash_allocation(
            cash_collected="200.00", worker_payout="150.00",
        )
        self.assertEqual(split, {
            "cash_collected": Decimal("200.00"),
            "worker_cash_retained": Decimal("150.00"),
            "airway_remittance_due": Decimal("50.00"),
            "additional_worker_payout_due": Decimal("0.00"),
        })

    def test_cod_cash_allocation_exact_match_and_invalid_amounts(self):
        split = calculate_cod_cash_allocation(
            cash_collected="150.00", worker_payout="150.00",
        )
        self.assertEqual(split["worker_cash_retained"], Decimal("150.00"))
        self.assertEqual(split["airway_remittance_due"], Decimal("0.00"))
        self.assertEqual(split["additional_worker_payout_due"], Decimal("0.00"))
        with self.assertRaises(InvalidJournal):
            calculate_cod_cash_allocation(
                cash_collected="-1.00", worker_payout="150.00",
            )
        with self.assertRaises(InvalidJournal):
            calculate_cod_cash_allocation(
                cash_collected="70.00", worker_payout="NaN",
            )


    def test_cod_capture_is_recorded_as_worker_cash_receivable_not_razorpay(self):
        payment = SimpleNamespace(
            pk=9013, amount=Decimal("70.00"), wallet_amount=Decimal("0.00"),
            order_id=89, booking_id=None, stage="balance", method="cod",
            paid_at=None, gateway_fee_recorded_at=None,
            gateway_fee_amount=None, gateway_fee_tax_amount=None,
        )
        journal = record_payment_capture(payment, source="worker_cash_collection")
        entries = list(journal.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            [(row.account.code, row.debit, row.credit) for row in entries],
            [("1020", Decimal("70.00"), Decimal("0.00")),
             ("2030", Decimal("0.00"), Decimal("70.00"))],
        )
        self.assertFalse(FinanceJournal.objects.filter(
            source_type="gateway_fee", source_id="9013"
        ).exists())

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


    def test_cod_cash_is_allocated_deterministically_across_appointment_earnings(self):
        from .services import allocate_cod_cash_across_earnings

        split = allocate_cod_cash_across_earnings(
            cash_collected="170.00",
            earnings=[
                {"earning_id": 22, "worker_payout": "100.00"},
                {"earning_id": 11, "worker_payout": "100.00"},
            ],
        )
        self.assertEqual(split["worker_cash_retained"], Decimal("170.00"))
        self.assertEqual(split["airway_remittance_due"], Decimal("0.00"))
        self.assertEqual(split["additional_worker_payout_due"], Decimal("30.00"))
        self.assertEqual(
            split["earning_allocations"],
            [
                {
                    "earning_id": 11,
                    "worker_payout": Decimal("100.00"),
                    "worker_cash_retained": Decimal("100.00"),
                    "additional_worker_payout_due": Decimal("0.00"),
                },
                {
                    "earning_id": 22,
                    "worker_payout": Decimal("100.00"),
                    "worker_cash_retained": Decimal("70.00"),
                    "additional_worker_payout_due": Decimal("30.00"),
                },
            ],
        )

    def test_cod_cash_allocation_reports_excess_remittance_across_earnings(self):
        from .services import allocate_cod_cash_across_earnings

        split = allocate_cod_cash_across_earnings(
            cash_collected="250.00",
            earnings=[
                {"earning_id": 11, "worker_payout": "100.00"},
                {"earning_id": 22, "worker_payout": "100.00"},
            ],
        )
        self.assertEqual(split["worker_cash_retained"], Decimal("200.00"))
        self.assertEqual(split["airway_remittance_due"], Decimal("50.00"))
        self.assertEqual(split["additional_worker_payout_due"], Decimal("0.00"))

    def test_cod_cash_allocation_rejects_duplicate_or_missing_earning_links(self):
        from .services import allocate_cod_cash_across_earnings

        with self.assertRaises(InvalidJournal):
            allocate_cod_cash_across_earnings(cash_collected="10", earnings=[])
        with self.assertRaises(InvalidJournal):
            allocate_cod_cash_across_earnings(
                cash_collected="10",
                earnings=[
                    {"earning_id": 1, "worker_payout": "5"},
                    {"earning_id": 1, "worker_payout": "5"},
                ],
            )


    def test_worker_recovery_uses_separate_receivable_account_not_cod_receivable(self):
        recovery = post_journal(
            idempotency_key="test:worker-recovery:asset",
            source_type="worker_recovery",
            source_id="review-1:earning-1",
            description="Worker refund recovery",
            lines=[
                {"account_code": "1040", "debit": "75.00", "credit": "0.00"},
                {"account_code": "5030", "debit": "0.00", "credit": "75.00"},
            ],
        )
        offset = post_journal(
            idempotency_key="test:worker-recovery:offset",
            source_type="worker_recovery_offset",
            source_id="item-1:earning-2",
            description="Future worker earning recovery offset",
            lines=[
                {"account_code": "2000", "debit": "25.00", "credit": "0.00"},
                {"account_code": "1040", "debit": "0.00", "credit": "25.00"},
            ],
        )
        recovery_codes = set(
            recovery.entries.select_related("account").values_list("account__code", flat=True)
        )
        offset_codes = set(
            offset.entries.select_related("account").values_list("account__code", flat=True)
        )
        self.assertEqual(recovery_codes, {"1040", "5030"})
        self.assertEqual(offset_codes, {"1040", "2000"})
        self.assertNotIn("1020", recovery_codes | offset_codes)



class WorkerRecoveryAdminFormTests(SimpleTestCase):
    def test_recovery_items_json_normalizes_amounts(self):
        form = WorkerRecoveryCaseAdminForm()
        form.cleaned_data = {
            "items_json": '[{"earning_id": 123, "amount": "250.5"}]'
        }
        items = form.clean_items_json()
        self.assertEqual(items, [{"earning_id": 123, "amount": "250.50"}])

    def test_recovery_items_json_rejects_duplicate_shape_and_non_positive_amounts(self):
        form = WorkerRecoveryCaseAdminForm()
        form.cleaned_data = {"items_json": '[{"earning_id": 123, "amount": "0"}]'}
        with self.assertRaises(ValidationError):
            form.clean_items_json()

        form.cleaned_data = {"items_json": '[{"earning_id": 123, "amount": "5", "worker_id": 9}]'}
        with self.assertRaises(ValidationError):
            form.clean_items_json()

    def test_recovery_items_json_requires_a_non_empty_list(self):
        form = WorkerRecoveryCaseAdminForm()
        form.cleaned_data = {"items_json": "[]"}
        with self.assertRaises(ValidationError):
            form.clean_items_json()

    def test_recovery_items_json_rejects_fractional_earning_ids(self):
        form = WorkerRecoveryCaseAdminForm()
        form.cleaned_data = {"items_json": '[{"earning_id": 123.5, "amount": "5.00"}]'}
        with self.assertRaises(ValidationError):
            form.clean_items_json()

    def test_recovery_items_json_rejects_sub_paise_amounts(self):
        form = WorkerRecoveryCaseAdminForm()
        form.cleaned_data = {"items_json": '[{"earning_id": 123, "amount": "5.005"}]'}
        with self.assertRaises(ValidationError):
            form.clean_items_json()



class PaymentRefundLedgerTests(TestCase):
    def _payment(self, *, payment_id, method, gateway_amount, wallet_amount):
        return SimpleNamespace(
            pk=payment_id,
            amount=Decimal(gateway_amount),
            wallet_amount=Decimal(wallet_amount),
            order_id=payment_id + 1000,
            booking_id=None,
            stage="advance",
            method=method,
            paid_at=timezone.now(),
            gateway_fee_recorded_at=None,
            gateway_fee_amount=None,
            gateway_fee_tax_amount=None,
            razorpay_payment_id=(f"pay_{payment_id}" if gateway_amount != "0.00" else ""),
        )

    def test_confirmed_wallet_refund_is_journalled_once(self):
        payment = self._payment(
            payment_id=9301, method="wallet",
            gateway_amount="0.00", wallet_amount="45.00",
        )
        record_payment_capture(payment, source="test")
        refund = SimpleNamespace(
            pk=9401, payment=payment, booking_id=9501,
            wallet_amount=Decimal("45.00"), gateway_amount=Decimal("0.00"),
            wallet_component_status="credited",
            wallet_credited_at=timezone.now(), gateway_refund_id="",
        )

        first = record_payment_refund_component(refund, component="wallet")
        second = record_payment_refund_component(refund, component="wallet")
        self.assertEqual(first.pk, second.pk)
        entries = list(first.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            [(row.account.code, row.debit, row.credit) for row in entries],
            [("2030", Decimal("45.00"), Decimal("0.00")),
             ("2020", Decimal("0.00"), Decimal("45.00"))],
        )

    def test_confirmed_gateway_refund_is_journalled_once(self):
        payment = self._payment(
            payment_id=9302, method="razorpay",
            gateway_amount="75.00", wallet_amount="0.00",
        )
        record_payment_capture(payment, source="test")
        refund = SimpleNamespace(
            pk=9402, payment=payment, booking_id=9502,
            wallet_amount=Decimal("0.00"), gateway_amount=Decimal("75.00"),
            gateway_component_status="processed",
            gateway_processed_at=timezone.now(), gateway_refund_id="rfnd_9302",
        )

        first = record_payment_refund_component(refund, component="gateway")
        second = record_payment_refund_component(refund, component="gateway")
        self.assertEqual(first.pk, second.pk)
        entries = list(first.entries.select_related("account").order_by("line_number"))
        self.assertEqual(
            [(row.account.code, row.debit, row.credit) for row in entries],
            [("2030", Decimal("75.00"), Decimal("0.00")),
             ("1010", Decimal("0.00"), Decimal("75.00"))],
        )
