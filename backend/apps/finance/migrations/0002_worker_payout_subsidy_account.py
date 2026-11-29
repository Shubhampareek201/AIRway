from django.db import migrations


def add_worker_subsidy_account(apps, schema_editor):
    Account = apps.get_model("finance", "FinanceAccount")
    Account.objects.get_or_create(
        code="5030",
        defaults={
            "name": "Worker Payout Subsidy Expense",
            "account_type": "expense",
            "normal_balance": "debit",
        },
    )


class Migration(migrations.Migration):
    dependencies = [("finance", "0001_initial")]
    operations = [migrations.RunPython(add_worker_subsidy_account, migrations.RunPython.noop)]
