from django.db import migrations, models


class Migration(migrations.Migration):
    dependencies = [("bookings", "0041_booking_follow_up")]
    operations = [
        migrations.AddField(
            model_name="workeroffer", name="alert_count",
            field=models.PositiveSmallIntegerField(default=1),
        ),
        migrations.AddField(
            model_name="workeroffer", name="last_alert_at",
            field=models.DateTimeField(null=True, blank=True),
        ),
        migrations.AddField(
            model_name="workeroffer", name="last_match_check_at",
            field=models.DateTimeField(null=True, blank=True),
        ),
    ]
