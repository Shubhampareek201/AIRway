from django.conf import settings
from django.db import migrations, models
import django.db.models.deletion


class Migration(migrations.Migration):
    dependencies = [("workers", "0028_worker_bank_review"), migrations.swappable_dependency(settings.AUTH_USER_MODEL)]
    operations = [
        migrations.CreateModel(
            name="WorkerServiceCertification",
            fields=[
                ("id", models.BigAutoField(auto_created=True, primary_key=True, serialize=False, verbose_name="ID")),
                ("created_at", models.DateTimeField(auto_now_add=True)),
                ("updated_at", models.DateTimeField(auto_now=True)),
                ("course", models.CharField(max_length=150)),
                ("assessment_reference", models.CharField(max_length=100, unique=True)),
                ("valid_until", models.DateField()),
                ("state", models.CharField(choices=[("pending", "Awaiting assessment review"), ("verified", "Verified"), ("revoked", "Revoked")], db_index=True, default="pending", max_length=12)),
                ("reviewed_at", models.DateTimeField(blank=True, null=True)),
                ("worker_id_snapshot", models.PositiveBigIntegerField(editable=False)),
                ("service_id_snapshot", models.PositiveBigIntegerField(editable=False)),
                ("worker_service", models.ForeignKey(null=True, on_delete=django.db.models.deletion.SET_NULL, related_name="certifications", to="workers.workerservice")),
                ("submitted_by", models.ForeignKey(on_delete=django.db.models.deletion.PROTECT, related_name="submitted_worker_certificates", to=settings.AUTH_USER_MODEL)),
                ("reviewed_by", models.ForeignKey(blank=True, null=True, on_delete=django.db.models.deletion.PROTECT, related_name="reviewed_worker_certificates", to=settings.AUTH_USER_MODEL)),
            ],
            options={"indexes": [models.Index(fields=["worker_service", "state", "valid_until"], name="worker_cert_current_idx")]},
        ),
    ]
