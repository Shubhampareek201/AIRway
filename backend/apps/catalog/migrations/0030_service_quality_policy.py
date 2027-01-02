from django.db import migrations, models
import django.db.models.deletion


class Migration(migrations.Migration):
    dependencies = [("catalog", "0029_alter_historicaladdon_pricing_change_reason_and_more")]

    operations = [
        migrations.CreateModel(
            name="ServiceQualityPolicy",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("inclusions", models.TextField(blank=True)),
                ("exclusions", models.TextField(blank=True)),
                ("warranty_days", models.PositiveSmallIntegerField(default=0)),
                ("warranty_terms", models.TextField(blank=True)),
                ("requires_verified_capabilities", models.BooleanField(default=False, help_text="Require admin-verified skills for this service even for task-neutral packages.")),
                ("service", models.OneToOneField(on_delete=django.db.models.deletion.CASCADE, related_name="quality_policy", to="catalog.service")),
            ],
        ),
    ]
