from decimal import Decimal

from django.db import migrations, models
import django.db.models.deletion
from django.db.models import Q
import django.utils.timezone


def seed_accounts(apps, schema_editor):
    Account = apps.get_model("finance", "FinanceAccount")
    accounts = [
        ("1000", "AIRway Business Bank", "asset", "debit"),
        ("1010", "Razorpay Settlement Clearing", "asset", "debit"),
        ("1020", "Cash Receivable from Workers", "asset", "debit"),
        ("2000", "Worker Earnings Payable", "liability", "credit"),
        ("2010", "Customer Refunds Payable", "liability", "credit"),
        ("2020", "Customer Wallet Liability", "liability", "credit"),
        ("1030", "Input GST Credit on Gateway Fees", "asset", "debit"),
        ("2030", "Customer Advance and Unearned Service Funds", "liability", "credit"),
        ("4000", "Service Revenue", "revenue", "credit"),
        ("4010", "AIRway Platform Revenue", "revenue", "credit"),
        ("5000", "Payment Gateway Fees", "expense", "debit"),
        ("5010", "Discounts and Rewards", "expense", "debit"),
        ("5020", "Refunds and Rework Costs", "expense", "debit"),
    ]
    Account.objects.bulk_create([
        Account(code=code, name=name, account_type=kind, normal_balance=normal)
        for code, name, kind, normal in accounts
    ])


class Migration(migrations.Migration):
    initial = True
    dependencies = []
    operations = [
        migrations.CreateModel(
            name="FinanceAccount",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("code", models.CharField(max_length=12, unique=True)),
                ("name", models.CharField(max_length=120)),
                ("account_type", models.CharField(choices=[("asset", "Asset"), ("liability", "Liability"), ("equity", "Equity"), ("revenue", "Revenue"), ("expense", "Expense")], max_length=12)),
                ("normal_balance", models.CharField(choices=[("debit", "Debit"), ("credit", "Credit")], max_length=6)),
                ("is_active", models.BooleanField(default=True)),
            ],
            options={"ordering": ["code"]},
        ),
        migrations.CreateModel(
            name="FinanceJournal",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("idempotency_key", models.CharField(max_length=160, unique=True)),
                ("source_type", models.CharField(db_index=True, max_length=64)),
                ("source_id", models.CharField(blank=True, db_index=True, max_length=100)),
                ("description", models.CharField(max_length=255)),
                ("effective_at", models.DateTimeField()),
                ("metadata", models.JSONField(blank=True, default=dict)),
                ("status", models.CharField(choices=[("draft", "Draft"), ("posted", "Posted")], db_index=True, default="draft", max_length=8)),
                ("posted_at", models.DateTimeField(blank=True, null=True)),
            ],
            options={"ordering": ["-effective_at", "-pk"]},
        ),
        migrations.CreateModel(
            name="FinanceJournalEntry",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("line_number", models.PositiveSmallIntegerField()),
                ("debit", models.DecimalField(decimal_places=2, default=Decimal("0"), max_digits=14)),
                ("credit", models.DecimalField(decimal_places=2, default=Decimal("0"), max_digits=14)),
                ("memo", models.CharField(blank=True, max_length=255)),
                ("account", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="entries", to="finance.financeaccount")),
                ("journal", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="entries", to="finance.financejournal")),
            ],
            options={"ordering": ["line_number", "pk"]},
        ),
        migrations.AddIndex(
            model_name="financejournal",
            index=models.Index(fields=["source_type", "source_id"], name="finance_journal_source_idx"),
        ),
        migrations.AddIndex(
            model_name="financejournal",
            index=models.Index(fields=["effective_at", "id"], name="finance_journal_date_idx"),
        ),
        migrations.AddConstraint(
            model_name="financejournalentry",
            constraint=models.UniqueConstraint(fields=("journal", "line_number"), name="unique_finance_journal_line"),
        ),
        migrations.AddConstraint(
            model_name="financejournalentry",
            constraint=models.CheckConstraint(condition=(Q(debit__gt=0, credit=0) | Q(credit__gt=0, debit=0)), name="finance_entry_one_positive_side"),
        ),
        migrations.AddIndex(
            model_name="financejournalentry",
            index=models.Index(fields=["account", "created_at"], name="finance_entry_account_date_idx"),
        ),
        migrations.RunPython(seed_accounts, migrations.RunPython.noop),
    ]
